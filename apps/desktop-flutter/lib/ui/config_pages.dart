/// 配置导入与管理页（§17.2 配置导入页 / 配置管理页，§7.5 配置验收）。
library;

import 'dart:async';
import 'dart:ui' show SemanticsRole;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/android_adb_profile.dart';
import '../core/android_bridge.dart';
import '../core/app_error.dart';
import '../core/android_config_execution.dart';
import '../core/config_failover.dart';
import '../core/config_carrier_decoder.dart';
import '../core/history_cross_site.dart';
import '../core/realtime_sync.dart';
import '../core/tmdb_config.dart';
import '../core/webdav_sync.dart';
import '../services/csp_jar_probe.dart';
import '../core/tmdb_route.dart';
import '../services/realtime_sync_engine.dart';
import '../services/storage.dart';
import '../services/android_connection_store.dart';
import '../state/app_state.dart';
import '../state/lan_mesh_sync.dart';
import '../state/sync_state.dart';
import 'common.dart';
import 'config_source_status_view.dart';
import 'glass_dialog.dart';
import 'glass_surface.dart';
import 'glass_widgets.dart';
import 'lan_mesh_section.dart';
import 'lan_sync_pairing_dialog.dart';
import 'settings_layout.dart';
import 'tmdb_account_section.dart';
import 'shell_unpack_dialogs.dart';
import 'toast.dart';
import 'tokens.dart';

/// 配置导入页：URL / 本地文件与猫源文件夹 / JSON 文本。
class ConfigPage extends StatefulWidget {
  const ConfigPage({super.key, required this.state});

  final AppState state;

  @override
  State<ConfigPage> createState() => _ConfigPageState();
}

class _ConfigPageState extends State<ConfigPage> {
  Future<void> _chooseAndroidExecution(int id) async {
    if (_busyIds.contains(id)) return;
    final record = widget.state.configRecordById(id);
    if (record == null) return;
    final connections = widget.state.androidConnections;
    String? selected = widget.state
        .androidExecutionForRecord(record)
        ?.profileConnectionKey;
    bool busy = false;
    AppError? error;
    await showGlassDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => GlassAlertDialog(
          constraints: const BoxConstraints(maxWidth: 528),
          key: const ValueKey('config-android-execution-dialog'),
          title: Text('运行配置：${record.name}'),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '默认：桌面运行；当前：${widget.state.androidExecutionLabelForRecord(record)}',
                ),
                const SizedBox(height: AppSpace.md),
                const Text('PC 展示/播放；安卓新增非激活副本，不切换安卓当前配置。此功能不支持本地 JAR/bundle。'),
                const SizedBox(height: AppSpace.md),
                if (connections.isEmpty)
                  const Text('先到安卓设备接入连接环境，再回来运行此配置。')
                else
                  Flexible(
                    child: SingleChildScrollView(
                      child: RadioGroup<String>(
                        groupValue: selected,
                        onChanged: (value) {
                          if (!busy) update(() => selected = value);
                        },
                        child: Column(
                          children: [
                            for (final connection in connections)
                              RadioListTile<String>(
                                key: ValueKey(
                                  'config-android-environment-${connection.connectionKey}',
                                ),
                                title: Text(
                                  connection.name.isEmpty
                                      ? connection.profile.target
                                      : connection.name,
                                ),
                                subtitle: Text(connection.profile.target),
                                value: connection.connectionKey,
                                enabled: !busy,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.only(top: AppSpace.md),
                    child: Text('正在准备安卓执行副本…'),
                  ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpace.md),
                    child: Text(
                      error!.userMessage,
                      key: const ValueKey('config-android-execution-error'),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('config-android-execution-prepare'),
              onPressed: busy || selected == null || connections.isEmpty
                  ? null
                  : () async {
                      update(() {
                        busy = true;
                        error = null;
                      });
                      setState(() => _busyIds.add(id));
                      try {
                        await widget.state.runConfigOnAndroid(id, selected!);
                        if (dialogContext.mounted) {
                          Navigator.of(dialogContext).pop();
                        }
                      } catch (failure) {
                        if (dialogContext.mounted) {
                          update(() {
                            error = failure is AppError
                                ? failure
                                : AppError(
                                    AppErrorKind.bridgeUnreachable,
                                    '安卓执行准备失败',
                                    cause: failure,
                                  );
                            busy = false;
                          });
                        }
                      } finally {
                        if (mounted) setState(() => _busyIds.remove(id));
                      }
                    },
              child: const Text('在所选环境运行'),
            ),
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _runOnPc(int id) async {
    if (_busyIds.contains(id)) return;
    setState(() => _busyIds.add(id));
    try {
      await widget.state.runConfigOnPc(id);
    } catch (error) {
      showToast(
        error is AppError ? error.userMessage : '切回桌面运行失败',
        kind: ToastKind.error,
      );
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  final TextEditingController _input = TextEditingController();
  final TextEditingController _name = TextEditingController();
  final _BackupAddressListController _backups = _BackupAddressListController();
  bool _busy = false;
  bool _pickingLocal = false;
  String? _resultMessage;
  bool _resultIsError = false;
  Object? _resultConfig;

  /// 加固壳解包引导是否正在跑：导入成功后自动弹，用户再点导入不能叠第二条。
  bool _shellUnpackFlowOpen = false;

  bool get _configInputIsInline =>
      ConfigCarrierDecoder.looksLikeInlineCarrier(_input.text.trim());

  /// 导入区是否展开。
  ///
  /// 默认收起：用户每次进这一页的**主要目的**是换配置或改一条记录，导入是
  /// 低频动作。一块 180px 的空输入框长期占据首屏，等于把最常用的列表挤到
  /// 折线以下（用户反馈 2026-11-05：「导入部分能默认收起来嘛」）。
  ///
  /// 例外：一条配置都没有时没有可管理的东西，唯一有意义的就是导入，
  /// 此时必须展开，否则用户进来看见一句"还没有保存的配置"却找不到入口。
  bool _importExpanded = false;

  /// 正在刷新/保存的记录 id。
  ///
  /// 存在的理由不是"好看"：刷新一条要真的打网络，用户完全可能在等待期间再
  /// 点一次同一行，或者点「全部刷新」——两路同时写同一条记录会让"最后写入"
  /// 变成随机的。这里把同一条记录的在途操作锁住。
  final Set<int> _busyIds = <int>{};
  bool _busyAll = false;

  /// 已渲染过的自动安装进度，用来过滤重复的进度通知。
  CspProvisionProgress _cspProgressSeen = const CspProvisionProgress();

  @override
  void initState() {
    super.initState();
    _importExpanded = widget.state.savedConfigs.isEmpty;
    _cspProgressSeen = widget.state.cspProvisionProgress;
    widget.state.addListener(_onStateChanged);
  }

  /// [AppState] 的通知很密集；只有进度或当前导入结果真的变了才重建。
  void _onStateChanged() {
    if (!mounted) return;
    final next = widget.state.cspProvisionProgress;
    var changed = next != _cspProgressSeen;
    _cspProgressSeen = next;
    if (_resultMessage != null &&
        !_resultIsError &&
        identical(_resultConfig, widget.state.config)) {
      // 可用数来自按配置/路由代次缓存的 siteItems，不重复遍历磁盘。
      final message = _successfulImportMessage;
      if (message != _resultMessage) {
        _resultMessage = message;
        changed = true;
      }
    }
    if (changed) setState(() {});
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _input.dispose();
    _name.dispose();
    _backups.dispose();
    super.dispose();
  }

  String get _successfulImportMessage =>
      '导入成功：${widget.state.config?.sites.length ?? 0} 个站点'
      '（可用 ${widget.state.usableSiteCount} 个），'
      '${widget.state.config?.lives.length ?? 0} 个直播源';

  Future<void> _import() async {
    final value = _input.text.trim();
    if (value.isEmpty) {
      setState(() {
        _resultIsError = true;
        _resultMessage = '请输入配置 URL、本地文件或文件夹路径或 JSON 文本';
      });
      return;
    }
    setState(() {
      _busy = true;
      _resultMessage = null;
      _resultConfig = null;
    });
    final name = _name.text.trim();
    final backups = _backups.resolve(primary: value);
    final succeeded = await widget.state.importConfig(
      value,
      displayName: name.isEmpty ? null : name,
      backupAddresses: backups,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _resultIsError = !succeeded;
      _resultConfig = succeeded ? widget.state.config : null;
      _resultMessage = succeeded
          ? _successfulImportMessage
          : widget.state.lastError?.userMessage ?? '导入失败';
    });

    // 导入成功且配置里有加固壳站源时，主动问一句「要不要现在解包」——
    // 用户不必自己去设置里找运行时（此前站点列表只说「需下载」，找不到入口）。
    if (succeeded) await _offerShellUnpackAfterImport();
  }

  /// 导入后的加固壳解包引导：确认框 → 多选（默认全选）→ 进度框。
  ///
  /// 全部可取消，取消后不下载运行时、不解包；同一时刻只允许一条这样的流程。
  Future<void> _offerShellUnpackAfterImport() async {
    if (_shellUnpackFlowOpen || !mounted) return;
    _shellUnpackFlowOpen = true;
    try {
      // 探测是异步的：等它 settle 再读暂存提示，否则永远读不到。
      await widget.state.shellTargetsProbe.timeout(
        const Duration(seconds: 10),
        onTimeout: () {},
      );
      if (!mounted) return;
      final items = widget.state.takePendingShellUnpackPrompt();
      if (items == null || items.isEmpty) return;
      await showShellUnpackPrompt(
        context,
        siteCount: items.length,
        runtimeInstalled: widget.state.shellRuntimeInstalled,
        onConfirm: () async {
          if (!mounted) return;
          final selected = await showShellUnpackSelection(
            context,
            items: items,
            runtimeStateLabel: widget.state.shellUnpackRuntimeStateLabel,
          );
          if (selected == null || selected.isEmpty || !mounted) return;
          final ticks = StreamController<ShellUnpackTick>();
          final progress = showShellUnpackProgress(
            context,
            jarCount: selected.length,
            ticks: ticks.stream,
          );
          try {
            await widget.state.unpackShellTargets(
              selected,
              onTick: (tick) {
                if (!ticks.isClosed) ticks.add(tick);
              },
            );
          } catch (error) {
            // 失败要落在对话框里（阶段 + 原因），不许静默关掉。
            if (!ticks.isClosed) ticks.addError(error);
          } finally {
            if (!ticks.isClosed) await ticks.close();
          }
          await progress;
        },
      );
    } finally {
      _shellUnpackFlowOpen = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _pickLocal({bool folder = false}) async {
    if (_busy || _pickingLocal) return;
    setState(() => _pickingLocal = true);
    try {
      final String? path;
      if (folder) {
        path = await FilePicker.getDirectoryPath(dialogTitle: '选择猫源本地包文件夹');
      } else {
        final file = await FilePicker.pickFile(dialogTitle: '选择配置文件或猫源 ZIP 包');
        if (file != null && file.path == null) {
          throw StateError('所选文件没有可用的本地路径，请选择本地文件');
        }
        path = file?.path;
      }
      final selectedPath = path;
      if (!mounted || selectedPath == null || selectedPath.trim().isEmpty) {
        return;
      }
      setState(() {
        _input.text = selectedPath;
        _resultMessage = null;
        _resultIsError = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _resultIsError = true;
        _resultMessage = '无法打开本地选择器：$error。可手动输入文件或文件夹路径。';
      });
    } finally {
      if (mounted) setState(() => _pickingLocal = false);
    }
  }

  Future<void> _importFixture() async {
    _input.text = 'packages/test-fixtures/config/minimal-tvbox.json';
    _backups.clear();
    await _import();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return SettingsRouteScaffold(
      title: const Text('配置导入与管理'),
      wallpaperUrl: widget.state.config?.wallpaper,
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: formPagePadding(context),
            sliver: SliverMainAxisGroup(
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 整行可点：标题本身就是开关，不必把指针精确移到右侧小按钮上
                      // （用户反馈 2026-11-05）。
                      //
                      // 标题前**不放图标**：图标会把文字整体右推 26px，于是它与下方
                      // 「已保存的配置」对不齐，看起来像缩进了一级的子菜单。两个区块是
                      // 平级关系，左边缘必须落在同一条竖线上。
                      _CollapsibleSectionHeader(
                        keyValue: 'config-import-toggle',
                        title: '导入新配置',
                        expanded: _importExpanded,
                        onTap: () =>
                            setState(() => _importExpanded = !_importExpanded),
                      ),
                      if (_importExpanded) ...[
                        Text(
                          '支持 HTTP(S) 配置地址、本地文件、猫源文件夹或直接粘贴 JSON 文本。'
                          '选择文件或文件夹后点击「导入」；导入失败不会覆盖已有配置。',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                        const SizedBox(height: AppSpace.md),
                        TextField(
                          controller: _name,
                          decoration: const InputDecoration(
                            labelText: '配置名称（可选）',
                          ),
                        ),
                        const SizedBox(height: AppSpace.md),
                        // URL 与本地路径都是单行输入；仅在粘贴多行文本或 JSON 载体时
                        // 自动撑开编辑区，避免常规地址上方出现大块空框破坏主次关系。
                        TextField(
                          controller: _input,
                          onChanged: (_) => setState(() {}),
                          minLines: _configInputIsInline ? 5 : 1,
                          maxLines: _configInputIsInline ? 8 : 3,
                          decoration: const InputDecoration(
                            labelText: '配置 URL / 本地路径 / JSON 文本',
                            alignLabelWithHint: true,
                          ),
                        ),
                        const SizedBox(height: AppSpace.md),
                        _BackupAddressEditor(
                          controller: _backups,
                          keyPrefix: 'config-import-backups',
                        ),
                        const SizedBox(height: AppSpace.lg),
                        // 「导入」与它真正服务的两个来源放**同一行**。
                        //
                        // 原来两个来源按钮被放在「配置名称」那一行的右端，与它们服务的
                        // 导入动作隔了一整个输入框；现在它们紧挨着导入按钮，读起来是
                        // 「导入（从文件 / 从 fixture / 从上面的内容）」。
                        Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            FilledButton.icon(
                              onPressed: _busy || _pickingLocal
                                  ? null
                                  : _import,
                              icon: _busy
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: LoadingBlock(
                                        center: false,
                                        size: 16,
                                      ),
                                    )
                                  : const Icon(Icons.playlist_add_check),
                              label: const Text('导入'),
                            ),
                            MenuAnchor(
                              style: const MenuStyle(
                                backgroundColor: WidgetStatePropertyAll(
                                  Colors.transparent,
                                ),
                                surfaceTintColor: WidgetStatePropertyAll(
                                  Colors.transparent,
                                ),
                                elevation: WidgetStatePropertyAll(0),
                                padding: WidgetStatePropertyAll(
                                  EdgeInsets.zero,
                                ),
                              ),
                              menuChildren: [
                                GlassPane(
                                  borderRadius: AppRadius.mdAll,
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        MenuItemButton(
                                          onPressed: () => _pickLocal(),
                                          child: const Text('选择文件（JSON / ZIP）'),
                                        ),
                                        MenuItemButton(
                                          onPressed: () =>
                                              _pickLocal(folder: true),
                                          child: const Text('选择文件夹（猫源包）'),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                              builder: (context, controller, child) =>
                                  OutlinedButton.icon(
                                    onPressed: _busy || _pickingLocal
                                        ? null
                                        : () => controller.isOpen
                                              ? controller.close()
                                              : controller.open(),
                                    icon: const Icon(Icons.folder_open),
                                    label: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text('选择本地文件'),
                                        SizedBox(width: 4),
                                        Icon(Icons.arrow_drop_down, size: 18),
                                      ],
                                    ),
                                  ),
                            ),
                            OutlinedButton.icon(
                              onPressed: _busy || _pickingLocal
                                  ? null
                                  : _importFixture,
                              icon: const Icon(Icons.science_outlined),
                              label: const Text('使用仓库 fixture'),
                            ),
                          ],
                        ),
                      ],
                      // 导入结果留在折叠区**外面**：收起之后仍然要能看到刚才那次导入
                      // 成功还是失败，否则用户收起面板就丢失了唯一的反馈。
                      if (_resultMessage != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          !_resultIsError && state.cspProvisionProgress.active
                              ? '$_resultMessage（站源正在后台准备，准备完成后刷新可用状态并自动加载首页）'
                              : _resultMessage!,
                          style: TextStyle(
                            color: _resultIsError
                                ? Theme.of(context).colorScheme.error
                                : Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ],
                      // 后台自动安装的进度/摘要：就贴在导入按钮与结果行下方，用户不必去
                      // 站点页逐条猜「到底在装还是缺 jar」。
                      if (state.cspProvisionProgress.active ||
                          (state.cspProvisionSummary ?? '').isNotEmpty) ...[
                        const SizedBox(height: 8),
                        CspProvisionProgressLine(
                          progress: state.cspProvisionProgress,
                          summary: state.cspProvisionSummary,
                        ),
                      ],

                      const Divider(height: AppSpace.xxl),
                    ],
                  ),
                ),
                _SavedConfigs(
                  state: state,
                  busyIds: _busyIds,
                  busyAll: _busyAll,
                  onActivate: (id) async {
                    await state.activateConfigRecord(id);
                    if (mounted) setState(() {});
                  },
                  onDelete: (id) async {
                    final record = state.configRecordById(id);
                    final confirmed = await showGlassDialog<bool>(
                      context: context,
                      builder: (dialogContext) => GlassAlertDialog(
                        key: const ValueKey('config-delete-confirm'),
                        title: const Text('删除配置记录'),
                        content: Text(
                          '将删除「${record?.name ?? '该配置'}」这条本地记录。'
                          '只删除记录，不删除站点源文件，也不影响安卓设备上的配置。',
                        ),
                        actions: [
                          TextButton(
                            key: const ValueKey('config-delete-cancel'),
                            onPressed: () =>
                                Navigator.of(dialogContext).pop(false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            key: const ValueKey('config-delete-ok'),
                            onPressed: () =>
                                Navigator.of(dialogContext).pop(true),
                            child: const Text('删除'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true) return;
                    await state.deleteConfigRecord(id);
                    if (mounted) setState(() {});
                  },
                  onRefresh: (id) async {
                    if (_busyIds.contains(id)) return;
                    setState(() => _busyIds.add(id));
                    final ok = await state.refreshConfigRecord(id);
                    if (!mounted) return;
                    final record = state.configRecordById(id);
                    setState(() => _busyIds.remove(id));
                    showToast(
                      ok
                          ? '已刷新：${record?.name ?? '配置'}（${record?.siteCount ?? 0} 个站点）'
                          : '刷新失败：${state.lastError?.userMessage ?? '未知错误'}',
                      kind: ok ? ToastKind.success : ToastKind.error,
                    );
                    setState(() {});
                  },
                  onRefreshAll: () async {
                    if (_busyAll) return;
                    setState(() => _busyAll = true);
                    final failures = await state.refreshAllConfigs();
                    if (!mounted) return;
                    final total = state.savedConfigs.length;
                    setState(() => _busyAll = false);
                    showToast(
                      failures.isEmpty
                          ? '已刷新全部 $total 个配置'
                          : '刷新完成：${total - failures.length} 个成功，'
                                '${failures.length} 个失败（${failures.join('、')}）',
                      kind: failures.isEmpty
                          ? ToastKind.success
                          : ToastKind.error,
                    );
                    setState(() {});
                  },
                  onEdit: (id) async {
                    if (_busyIds.contains(id)) return;
                    final record = state.configRecordById(id);
                    if (record == null) return;
                    final result = await _showEditConfigDialog(context, record);
                    if (result == null || !mounted) return;
                    if (result.name == record.name.trim() &&
                        result.origin == record.origin.trim() &&
                        listEquals(result.backupUrls, record.backupUrls)) {
                      return;
                    }
                    setState(() => _busyIds.add(id));
                    final ok = await state.editConfigRecord(
                      id,
                      name: result.name,
                      origin: result.origin,
                      backupUrls: result.backupUrls,
                    );
                    if (!mounted) return;
                    setState(() => _busyIds.remove(id));
                    showToast(
                      ok
                          ? '已保存：${result.name.isEmpty ? record.name : result.name}'
                          : '保存失败：${state.lastError?.userMessage ?? '未知错误'}',
                      kind: ok ? ToastKind.success : ToastKind.error,
                    );
                    setState(() {});
                  },
                  onRunOnAndroid: _chooseAndroidExecution,
                  onRunOnPc: _runOnPc,
                  onCopyOrigin: (value) async {
                    await Clipboard.setData(ClipboardData(text: value));
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// TMDB 设置页（`docs/phase4/design/04` §10）。
///
/// 设计要点：
/// - Key/Token 默认掩码，可切换明文；**不写入日志**（`03` §5.4）；
/// - 「重置为默认规则」需二次确认（`04` §10.2）；
/// - 偏好修改即生效并自动保存；测试连接仍由用户显式发起。
class TmdbSettingsPage extends StatefulWidget {
  const TmdbSettingsPage({super.key, required this.state});

  final AppState state;

  @override
  State<TmdbSettingsPage> createState() => _TmdbSettingsPageState();
}

class _TmdbSettingsPageState extends State<TmdbSettingsPage> {
  late TmdbConfig _draft;
  late final TextEditingController _apiKey;
  late final TextEditingController _accessToken;
  late final TextEditingController _omdbKey;
  late final TextEditingController _mdblistKey;
  late final TextEditingController _apiBase;
  late final TextEditingController _imageBase;
  late final TextEditingController _language;
  late final FocusNode _apiBaseFocus;
  late final FocusNode _imageBaseFocus;
  final TextEditingController _siteRule = TextEditingController();
  final TextEditingController _allowRule = TextEditingController();
  final TextEditingController _denyRule = TextEditingController();
  bool _showApiKey = false;
  bool _showAccessToken = false;
  bool _showOmdbKey = false;
  bool _showMdblistKey = false;
  bool _busy = false;
  bool _imageBusy = false;
  String? _testResult;
  String? _imageTestResult;
  String? _saveResult;
  String? _saveError;
  String? _apiBaseError;
  String? _imageBaseError;

  /// 用户点了「自定义…」但还没改地址：下拉先停在「自定义…」。
  ///
  /// 纯瞬态：选择内置线路或成功提交地址（[ _changeEndpoint ]）都会清掉它，
  /// 之后下拉继续按 `_draft` 每帧反查。
  bool _apiCustom = false;
  bool _imageCustom = false;
  int _revision = 0;
  static final _saveQueues = Expando<Future<void>>();
  static final _pendingConfigs = Expando<TmdbConfig>();
  static final _saveErrors = Expando<String>();

  /// 下拉的「自定义…」哨兵值：与任何内置线路地址都不重合。
  static const String _customRoute = '__custom__';

  @override
  void initState() {
    super.initState();
    final pending = _pendingConfigs[widget.state];
    _draft = pending ?? widget.state.tmdbUserConfig;
    _saveError = _saveErrors[widget.state];
    _apiKey = TextEditingController(text: _draft.apiKey);
    _accessToken = TextEditingController(text: _draft.accessToken);
    _omdbKey = TextEditingController(text: _draft.omdbApiKey);
    _mdblistKey = TextEditingController(text: _draft.mdblistApiKey);
    _apiBase = TextEditingController(text: _draft.apiBase);
    _imageBase = TextEditingController(text: _draft.imageBase);
    _language = TextEditingController(text: _draft.language);
    _apiBaseFocus = FocusNode();
    _imageBaseFocus = FocusNode();
    _syncAutoEndpoints();
    if (pending != null) {
      _saveQueues[widget.state]?.then((_) {
        if (!mounted || !identical(_draft, pending)) return;
        setState(() {
          _saveError = _saveErrors[widget.state];
          if (_apiBaseError == null && _imageBaseError == null) {
            _saveResult = _saveError ?? '已自动保存（凭据仅保存在本机）';
          }
        });
      });
    }
  }

  @override
  void dispose() {
    _apiKey.dispose();
    _accessToken.dispose();
    _omdbKey.dispose();
    _mdblistKey.dispose();
    _apiBase.dispose();
    _imageBase.dispose();
    _language.dispose();
    _apiBaseFocus.dispose();
    _imageBaseFocus.dispose();
    _siteRule.dispose();
    _allowRule.dispose();
    _denyRule.dispose();
    super.dispose();
  }

  void _commit(TmdbConfig config) {
    final revision = ++_revision;
    final state = widget.state;
    _pendingConfigs[state] = config;
    setState(() {
      _draft = config;
      _testResult = null;
      _imageTestResult = null;
      _saveResult = '正在自动保存…';
    });
    final pending = (_saveQueues[state] ?? Future<void>.value()).then((
      _,
    ) async {
      bool saved;
      try {
        saved = await state.saveTmdbConfig(config);
      } catch (_) {
        saved = false;
      }
      if (identical(_pendingConfigs[state], config)) {
        _pendingConfigs[state] = null;
        _saveErrors[state] = saved ? null : '自动保存失败，请重新修改后重试';
      }
      if (!mounted || !identical(_draft, config)) return;
      setState(() {
        _saveError = saved ? null : '自动保存失败，请重新修改后重试';
        _syncAutoEndpoints();
        if (revision == _revision) {
          _saveResult = saved ? '已自动保存（凭据仅保存在本机）' : _saveError;
        }
      });
    });
    _saveQueues[state] = pending;
  }

  bool _validEndpoint(String text) {
    if (text.isEmpty) return true;
    final uri = Uri.tryParse(text);
    return !RegExp(r'\s').hasMatch(text) &&
        uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty &&
        (!uri.hasPort || (uri.port > 0 && uri.port <= 65535));
  }

  void _changeEndpoint(String value, {required bool image}) {
    final text = value.trim();
    final valid = _validEndpoint(text);
    setState(() {
      if (image) {
        _imageBaseError = valid ? null : '请输入完整的 http 或 https 图片地址';
      } else {
        _apiBaseError = valid ? null : '请输入完整的 http 或 https API 地址';
      }
    });
    if (!valid) {
      _revision++;
      setState(() {
        _saveResult = null;
        _testResult = null;
        _imageTestResult = null;
      });
      return;
    }
    setState(() {
      // 手打回内置地址时下拉重新显示该线路；手打未知地址自然落到「自定义…」。
      if (image) {
        _imageCustom = false;
      } else {
        _apiCustom = false;
      }
    });
    if (image) {
      // 手打图片地址与预设同一条语义：后景跟着换到同一线路。只提交 imageBase 的话，
      // 本次会话里海报走反代、详情页背景仍走官方图床，要等重启走 `sanitize()` 规则
      // 15 才纠回来。输入框保留用户打的那串，不在这里归一化。
      final base = text.isEmpty ? tmdbDefaultImageBase : text;
      _commit(
        _draft.copyWith(
          imageBase: base,
          backdropBase: tmdbImageBaseOf(base, tmdbDefaultBackdropSize),
        ),
      );
      return;
    }
    _commit(_draft.copyWith(apiBase: text.isEmpty ? tmdbDefaultApiBase : text));
  }

  /// 当前 API 地址命中哪条内置线路；未命中算「自定义」。
  ///
  /// 每帧从 `_draft` 反查而不是缓存选中项：地址可能来自手打输入、预设提交或
  /// 手改 settings.json。命不中任何内置线路时下拉落到「自定义…」哨兵，绝不因为
  /// 值不在候选里断言（对照 `settings_detail_pages.dart` 的倍速下拉）。
  ///
  /// 唯一覆盖它的是瞬态标志 [_apiCustom]：用户刚点「自定义…」、配置还没变时，
  /// 下拉要立即显示「自定义…」，否则看起来像这一下没生效。
  TmdbRouteOption? get _apiRoute => tmdbApiRouteOf(_draft.apiBase);

  TmdbRouteOption? get _imageRoute => tmdbImageRouteOf(_draft.imageBase);

  /// 自动线路的输入框显示**解析后的地址**，而不是哨兵 `auto`。
  ///
  /// 配置里存的永远是 `auto`（解析发生在读取配置时），把字面量 `auto` 摆进
  /// 输入框会让人以为要往里手打这个串。非自动一律不动输入框：用户手打的那串
  /// 必须原样留着，否则边打边被改写。
  void _syncAutoEndpoints() {
    final status = widget.state.tmdbRouteStatus();
    if (tmdbIsAutoRoute(_draft.apiBase)) _apiBase.text = status.apiBase;
    if (tmdbIsAutoRoute(_draft.imageBase)) _imageBase.text = status.imageBase;
  }

  /// 「当前实际线路」一行：自动模式是已解析的主机。
  ///
  /// 不缓存：解析结果随测速与失败切换变化，每帧从 state 反查才不会显示过期地址。
  String _routeStatusLine() {
    final status = widget.state.tmdbRouteStatus();
    final suffix = status.apiAuto || status.imageAuto ? '（自动，测速后可能变化）' : '';
    return '当前 API：${status.apiHost}　·　图片：${status.imageHost}$suffix';
  }

  /// 下拉候选：内置线路 + 末尾「自定义…」。
  List<DropdownMenuItem<String>> _routeItems(List<TmdbRouteOption> routes) => [
    for (final option in routes)
      DropdownMenuItem(value: option.value, child: Text(option.label)),
    const DropdownMenuItem(value: _customRoute, child: Text('自定义…')),
  ];

  /// 选中内置 API 线路：立即提交，并把归一化后的地址回填输入框。
  ///
  /// 输入框里显示的是 `sanitize()` 之后真正生效的地址（预设的 [value] 不带
  /// `/3`），与用户手打地址走同一条归一化路径。
  Future<void> _pickApiRoute(String? value) async {
    if (value == null) return;
    if (value == _customRoute) {
      // 自定义不改变任何地址：下拉先停在「自定义…」，焦点交给输入框。
      setState(() => _apiCustom = true);
      _apiBaseFocus.requestFocus();
      return;
    }
    final next = _draft.copyWith(apiBase: value).sanitize();
    setState(() {
      _apiCustom = false;
      _apiBaseError = null;
    });
    _commit(next);
    if (tmdbIsAutoRoute(next.apiBase)) {
      // 自动线路的具体地址只有 state 解析得出，配置落盘后才拿得到。
      await _saveQueues[widget.state];
      if (!mounted) return;
      _syncAutoEndpoints();
      return;
    }
    _apiBase.text = next.apiBase;
  }

  /// 选中内置图片线路：必须走 [TmdbConfig.withImageRoute]，海报与后景同线路。
  Future<void> _pickImageRoute(String? value) async {
    if (value == null) return;
    if (value == _customRoute) {
      setState(() => _imageCustom = true);
      _imageBaseFocus.requestFocus();
      return;
    }
    final next = _draft.withImageRoute(value);
    setState(() {
      _imageCustom = false;
      _imageBaseError = null;
    });
    _commit(next);
    if (tmdbIsAutoRoute(next.imageBase)) {
      await _saveQueues[widget.state];
      if (!mounted) return;
      _syncAutoEndpoints();
      return;
    }
    _imageBase.text = next.imageBase;
  }

  /// 测试当前图片线路：与「测试连接」同族，但探测的是海报/背景走的图床。
  Future<void> _testImageRoute() async {
    final revision = _revision;
    setState(() {
      _imageBusy = true;
      _imageTestResult = null;
    });
    await _saveQueues[widget.state];
    final result = await widget.state.testTmdbImageRoute();
    if (!mounted) return;
    setState(() {
      _imageBusy = false;
      if (revision == _revision) _imageTestResult = result;
    });
  }

  /// 「重新测速」：只对自动图片线路有意义。
  ///
  /// 结论复用「测试图片线路」那一行（同一个 key）：用户要的答案都是「这条线路
  /// 现在通不通、多快」，两行并排只会留下两份互相覆盖的数字。
  Future<void> _respeedRoutes() async {
    final revision = _revision;
    setState(() {
      _imageBusy = true;
      _imageTestResult = null;
    });
    await _saveQueues[widget.state];
    final result = await widget.state.refreshTmdbAutoRoutes();
    if (!mounted) return;
    setState(() {
      _imageBusy = false;
      if (revision == _revision) _imageTestResult = result;
      // 测速可能换了线路：说明行与输入框里的地址都要跟着变。
      _syncAutoEndpoints();
    });
  }

  Future<void> _test() async {
    final revision = _revision;
    setState(() {
      _busy = true;
      _testResult = null;
    });
    await _saveQueues[widget.state];
    final result = await widget.state.testTmdbConnection();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (revision == _revision) _testResult = result;
    });
  }

  Future<void> _resetRules() async {
    final confirmed = await showGlassDialog<bool>(
      context: context,
      builder: (context) => GlassAlertDialog(
        key: const ValueKey('tmdb-reset-confirm'),
        title: const Text('重置为默认站点规则'),
        content: const Text('将把「禁用站点」恢复为默认的 11 条规则，并清空自定义的启用/白名单规则。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('重置'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!mounted) return;
    _commit(
      _draft
          .copyWith(enabledSites: const [], allowedSites: const [])
          .withDefaultDisabledRules(),
    );
  }

  void _addRule(
    TextEditingController controller,
    List<String> current,
    void Function(List<String>) apply,
  ) {
    final value = controller.text.trim();
    if (value.isEmpty) return;
    if (current.contains(value)) return;
    apply([...current, value]);
    controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SettingsRouteScaffold(
      title: const Text('TMDB 设置'),
      wallpaperUrl: widget.state.config?.wallpaper,
      body: ListView(
        // 表单收进限宽内容列（见 `formPagePadding`）。
        padding: formPagePadding(context),
        children: [
          SwitchListTile(
            key: const ValueKey('tmdb-enabled'),
            title: const Text('启用 TMDB 增强'),
            subtitle: const Text('关闭后等同未配置：不发起任何 TMDB 请求'),
            value: _draft.enabled,
            onChanged: (value) => _commit(_draft.copyWith(enabled: value)),
          ),
          SettingsSection(
            title: '凭据',
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('tmdb-api-key'),
                      controller: _apiKey,
                      onChanged: (value) =>
                          _commit(_draft.copyWith(apiKey: value.trim())),
                      obscureText: !_showApiKey,
                      decoration: const InputDecoration(
                        labelText: 'API Key（v3）',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: const ValueKey('tmdb-api-key-toggle'),
                    onPressed: () => setState(() => _showApiKey = !_showApiKey),
                    child: Text(_showApiKey ? '隐藏' : '显示'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('tmdb-access-token'),
                      controller: _accessToken,
                      onChanged: (value) =>
                          _commit(_draft.copyWith(accessToken: value.trim())),
                      obscureText: !_showAccessToken,
                      decoration: const InputDecoration(
                        labelText: 'API Read Access Token（应用）',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: const ValueKey('tmdb-access-token-toggle'),
                    onPressed: () =>
                        setState(() => _showAccessToken = !_showAccessToken),
                    child: Text(_showAccessToken ? '隐藏' : '显示'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('tmdb-omdb-key'),
                      controller: _omdbKey,
                      onChanged: (value) =>
                          _commit(_draft.copyWith(omdbApiKey: value.trim())),
                      obscureText: !_showOmdbKey,
                      decoration: const InputDecoration(
                        labelText: 'OMDB API Key（可选）',
                        helperText:
                            '用于详情页 IMDb / 烂番茄 / Metacritic 评分；留空则不请求 OMDb',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: const ValueKey('tmdb-omdb-key-toggle'),
                    onPressed: () =>
                        setState(() => _showOmdbKey = !_showOmdbKey),
                    child: Text(_showOmdbKey ? '隐藏' : '显示'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('tmdb-mdblist-key'),
                      controller: _mdblistKey,
                      onChanged: (value) => _commit(
                        _draft.copyWith(mdblistApiKey: value.trim()),
                      ),
                      obscureText: !_showMdblistKey,
                      decoration: const InputDecoration(
                        labelText: 'MDBList API Key（可选）',
                        hintText: '用于作品元数据和多平台评分，留空则不请求',
                        helperText:
                            '支持 IMDb / 烂番茄 / 爆米花 / Metacritic / Trakt / Letterboxd / MAL / RogerEbert / MDBList；同时配置 OMDb 时优先 MDBList 并由 OMDb 补缺',
                        helperMaxLines: 3,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: const ValueKey('tmdb-mdblist-key-toggle'),
                    onPressed: () =>
                        setState(() => _showMdblistKey = !_showMdblistKey),
                    child: Text(_showMdblistKey ? '隐藏' : '显示'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SelectableText(
                '日志与诊断中只出现掩码：key=${_draft.redactedApiKey} '
                'token=${_draft.redactedAccessToken} '
                'omdb=${_draft.redactedOmdbApiKey} '
                'mdblist=${_draft.redactedMdblistApiKey}',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          TmdbAccountSection(
            account: widget.state.tmdbAccount,
            credentialChanges: widget.state,
          ),
          SettingsSection(
            title: '服务',
            children: [
              _routeDropdown(
                fieldKey: 'tmdb-api-route',
                label: 'API 线路',
                value: (_apiCustom ? null : _apiRoute)?.value ?? _customRoute,
                items: _routeItems(tmdbApiRoutes),
                onChanged: _pickApiRoute,
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('tmdb-api-base'),
                controller: _apiBase,
                focusNode: _apiBaseFocus,
                onChanged: (value) => _changeEndpoint(value, image: false),
                decoration: InputDecoration(
                  errorText: _apiBaseError,
                  labelText: 'API 主机',
                  hintText: 'https://api.tmdb.org/3',
                  // 选中内置线路时用线路说明代替提示语；自定义时只有 hintText。
                  helperText: _apiRoute?.note,
                  helperMaxLines: 2,
                ),
              ),
              const SizedBox(height: 12),
              _routeDropdown(
                fieldKey: 'tmdb-image-route',
                label: '图片线路',
                value:
                    (_imageCustom ? null : _imageRoute)?.value ?? _customRoute,
                items: _routeItems(tmdbImageRoutes),
                onChanged: _pickImageRoute,
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('tmdb-image-base'),
                controller: _imageBase,
                focusNode: _imageBaseFocus,
                onChanged: (value) => _changeEndpoint(value, image: true),
                decoration: InputDecoration(
                  errorText: _imageBaseError,
                  labelText: '图片主机',
                  hintText: 'https://images.tmdb.org/t/p/w342',
                  helperText: _imageRoute?.note,
                  helperMaxLines: 2,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _routeStatusLine(),
                key: const ValueKey('tmdb-route-status'),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              SettingsActions(
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('tmdb-image-test'),
                    onPressed: _imageBusy ? null : _testImageRoute,
                    icon: const Icon(Icons.image_outlined),
                    label: const Text('测试图片线路'),
                  ),
                  // 只有自动线路有「测速择优」这回事；固定线路的按钮会让人以为
                  // 点一下能换线路。
                  if (tmdbIsAutoRoute(_draft.imageBase))
                    OutlinedButton.icon(
                      key: const ValueKey('tmdb-route-respeed'),
                      onPressed: _imageBusy ? null : _respeedRoutes,
                      icon: const Icon(Icons.speed),
                      label: const Text('重新测速'),
                    ),
                  if (_imageBusy)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: LoadingBlock(center: false, size: 16),
                    ),
                ],
              ),
              if (_imageTestResult != null) ...[
                const SizedBox(height: 8),
                Text(
                  _imageTestResult!,
                  key: const ValueKey('tmdb-image-test-result'),
                  style: theme.textTheme.bodyMedium,
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('tmdb-language'),
                controller: _language,
                onChanged: (value) => _commit(
                  _draft.copyWith(
                    language: value.trim().isEmpty
                        ? tmdbDefaultLanguage
                        : value.trim(),
                  ),
                ),
                decoration: const InputDecoration(
                  labelText: '语言',
                  hintText: 'zh-CN',
                ),
              ),
            ],
          ),
          SettingsSection(
            title: '匹配',
            children: [
              SwitchListTile(
                key: const ValueKey('tmdb-smart-match'),
                title: const Text('智能匹配'),
                value: _draft.smartMatch,
                onChanged: (value) =>
                    _commit(_draft.copyWith(smartMatch: value)),
              ),
              SwitchListTile(
                key: const ValueKey('tmdb-heuristic'),
                title: const Text('启发式季度推断'),
                subtitle: const Text('关闭后证据不足时不再猜测季度（保持「未确定季度」）'),
                value: _draft.heuristicSeasonGuessing,
                onChanged: (value) =>
                    _commit(_draft.copyWith(heuristicSeasonGuessing: value)),
              ),
            ],
          ),
          SettingsSection(
            title: '站点规则',
            children: [
              _ruleSection(
                label: '启用站点（留空 = 全部允许）',
                keyPrefix: 'tmdb-enabled-sites',
                controller: _siteRule,
                values: _draft.enabledSites,
                onAdd: () => _addRule(
                  _siteRule,
                  _draft.enabledSites,
                  (next) => _commit(_draft.copyWith(enabledSites: next)),
                ),
                onRemove: (value) => _commit(
                  _draft.copyWith(
                    enabledSites: [..._draft.enabledSites]..remove(value),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _ruleSection(
                label: '白名单（精确命中优先于禁用规则）',
                keyPrefix: 'tmdb-allowed-sites',
                controller: _allowRule,
                values: _draft.allowedSites,
                onAdd: () => _addRule(
                  _allowRule,
                  _draft.allowedSites,
                  (next) => _commit(_draft.copyWith(allowedSites: next)),
                ),
                onRemove: (value) => _commit(
                  _draft.copyWith(
                    allowedSites: [..._draft.allowedSites]..remove(value),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _ruleSection(
                label: '禁用站点',
                keyPrefix: 'tmdb-disabled-sites',
                controller: _denyRule,
                values: _draft.disabledSites,
                onAdd: () => _addRule(
                  _denyRule,
                  _draft.disabledSites,
                  (next) => _commit(
                    _draft.copyWith(
                      disabledSites: next,
                      excludeKeywordsConfigured: true,
                    ),
                  ),
                ),
                onRemove: (value) => _commit(
                  _draft.copyWith(
                    disabledSites: [..._draft.disabledSites]..remove(value),
                    excludeKeywordsConfigured: true,
                  ),
                ),
              ),
              const Divider(),
              SettingsActions(
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('tmdb-reset-rules'),
                    onPressed: _resetRules,
                    icon: const Icon(Icons.restart_alt),
                    label: const Text('重置为默认规则'),
                  ),
                ],
              ),
            ],
          ),
          const Divider(height: AppSpace.xl),
          const Text('修改即生效并自动保存'),
          const SizedBox(height: 8),
          SettingsActions(
            children: [
              OutlinedButton.icon(
                key: const ValueKey('tmdb-test'),
                onPressed: _busy ? null : _test,
                icon: const Icon(Icons.wifi_tethering),
                label: const Text('测试连接'),
              ),
              if (_busy) ...[
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: LoadingBlock(center: false, size: 16),
                ),
              ],
            ],
          ),
          if (_testResult != null) ...[
            const SizedBox(height: 8),
            Text(
              _testResult!,
              key: const ValueKey('tmdb-test-result'),
              style: theme.textTheme.bodyMedium,
            ),
          ],
          if (_saveResult != null) ...[
            const SizedBox(height: 8),
            Text(_saveResult!, key: const ValueKey('tmdb-save-result')),
          ],
          if (_saveError != null && _saveError != _saveResult) ...[
            const SizedBox(height: 8),
            Text(
              _saveError!,
              key: const ValueKey('tmdb-save-error'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: 8),
          SelectableText(
            '设置文件：${widget.state.tmdbSettingsPath}',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  /// 线路下拉：与输入框同一套描边样式（InputDecorator 兜住 label 与边框）。
  ///
  /// 用 [DropdownButton] 而非 `DropdownButtonFormField`：后者的值是 FormField
  /// 内部状态，构造后不再随外部变化——而这里的当前值必须每帧从 `_draft` 反查
  /// （手打地址后下拉要立刻回到「自定义…」）。
  Widget _routeDropdown({
    required String fieldKey,
    required String label,
    required String value,
    required List<DropdownMenuItem<String>> items,
    required ValueChanged<String?> onChanged,
  }) => InputDecorator(
    decoration: InputDecoration(
      labelText: label,
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
    ),
    child: DropdownButtonHideUnderline(
      child: SettingsDropdown<String>(
        key: ValueKey(fieldKey),
        value: value,
        isExpanded: true,
        items: items,
        onChanged: onChanged,
      ),
    ),
  );

  Widget _ruleSection({
    required String label,
    required String keyPrefix,
    required TextEditingController controller,
    required List<String> values,
    required VoidCallback onAdd,
    required ValueChanged<String> onRemove,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: ValueKey('$keyPrefix-input'),
                controller: controller,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '输入站点 key 或名称',
                ),
                onSubmitted: (_) => onAdd(),
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              key: ValueKey('$keyPrefix-add'),
              tooltip: '添加',
              onPressed: onAdd,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (values.isEmpty)
          const Text('（空）')
        else
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final value in values)
                InputChip(
                  key: ValueKey('$keyPrefix-chip-$value'),
                  label: Text(value),
                  onDeleted: () => onRemove(value),
                ),
            ],
          ),
      ],
    );
  }
}

/// 换配置选择器：只做一件事——切到另一条已保存的配置。
///
/// 与 [ConfigPage] 刻意分开：那是"维护配置"的地方（导入、编辑、刷新、删除），
/// 而用户点顶栏「配置：xxx」想要的是"换一个源"。两件事混在一页时，换配置这个
/// 高频动作会被 180px 的导入表单挤到首屏之外（用户反馈 2026-11-05）。
///
/// 返回被选中的记录 id；取消与管理返回 `null`。管理通过可选回调通知宿主。
class ConfigSwitcherDialog extends StatelessWidget {
  const ConfigSwitcherDialog({
    super.key,
    required this.records,
    required this.activeId,
    this.onManage,
  });

  final List<ConfigRecord> records;
  final int? activeId;
  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dialogTheme = DialogTheme.of(context);
    final sortedRecords = [...records]
      ..sort((a, b) {
        final aUsed = a.lastUsedAt;
        final bUsed = b.lastUsedAt;
        if (aUsed != null && bUsed != null) {
          final recent = bUsed.compareTo(aUsed);
          if (recent != 0) return recent;
        } else if (aUsed != null) {
          return -1;
        } else if (bUsed != null) {
          return 1;
        }
        final updated = b.updatedAt.compareTo(a.updatedAt);
        return updated != 0 ? updated : b.id.compareTo(a.id);
      });
    final ink = glassSecondaryInkOf(theme);
    final actionStyle = TextButton.styleFrom(foregroundColor: ink);
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '选择一个配置后，浏览与直播会改用它的站点。当前配置不会被删除。',
          style: theme.textTheme.bodySmall?.copyWith(color: ink),
        ),
        const SizedBox(height: 8),
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: sortedRecords.length,
            itemBuilder: (context, index) {
              final record = sortedRecords[index];
              final isActive = record.id == activeId;
              return ListTile(
                key: ValueKey('config-switch-option-${record.id}'),
                dense: true,
                selected: isActive,
                // 已经是它就没有可切的，直接禁用；这与列表页保持一致。
                onTap: isActive
                    ? null
                    : () => Navigator.of(context).pop(record.id),
                title: Text(record.name),
                subtitle: DefaultTextStyle.merge(
                  style: TextStyle(color: ink),
                  child: ConfigSourceStatusView(
                    key: ValueKey('config-switch-source-${record.id}'),
                    record: record,
                    metadata: _isWebDavPlaceholder(record)
                        ? '仅同步地址，点击加载'
                        : '站点 ${record.siteCount} · 直播 ${record.liveCount}'
                              '${record.backupUrls.isEmpty ? '' : ' · 备用 ${record.backupUrls.length}'}'
                              '${record.bridgeInterfaceKey.isEmpty ? '' : ' · 安卓设备源'}',
                  ),
                ),
                trailing: isActive
                    ? TagChip(
                        keyValue: 'config-switch-current-${record.id}',
                        label: '使用中',
                        emphasized: true,
                      )
                    : const Icon(Icons.chevron_right, size: 18),
              );
            },
          ),
        ),
      ],
    );
    final actions = <Widget>[
      if (onManage != null)
        TextButton.icon(
          key: const ValueKey('config-switcher-manage'),
          style: actionStyle,
          onPressed: () {
            Navigator.of(context).pop();
            onManage!();
          },
          icon: const Icon(Icons.settings_outlined, size: 18),
          label: const Text('配置管理'),
        ),
      TextButton(
        key: const ValueKey('config-switcher-cancel'),
        style: actionStyle,
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
    ];
    return Dialog(
      key: const ValueKey('config-switcher'),
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      semanticsRole: SemanticsRole.alertDialog,
      child: GlassSurface(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Material(
          type: MaterialType.transparency,
          child: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  namesRoute: true,
                  child: Text(
                    '切换配置',
                    style:
                        dialogTheme.titleTextStyle ??
                        (theme.useMaterial3
                            ? theme.textTheme.headlineSmall
                            : theme.textTheme.titleLarge),
                  ),
                ),
                const SizedBox(height: AppSpace.lg),
                // A finite height lets long lists scroll without intrinsic sizing.
                Flexible(child: content),
                const SizedBox(height: AppSpace.xl),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: AppSpace.sm,
                  children: actions,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 可折叠区块的标题行：整行就是开关。
///
/// 用户反馈（2026-11-05）：「最好是点击整行就能折叠和展开」。只让右侧那个小
/// 按钮可点，等于要求用户把指针精确移到一颗 18px 的图标上——在桌面端这比
/// 点一个整行长条费劲得多。
///
/// 标题**不带前导图标**：带了之后文字右移，与下方「已保存的配置」左边缘对不
/// 齐，看起来像缩进了一级的子菜单，而两者本是平级区块。
class _CollapsibleSectionHeader extends StatelessWidget {
  const _CollapsibleSectionHeader({
    required this.title,
    required this.expanded,
    required this.onTap,
    this.keyValue,
  });

  final String title;
  final bool expanded;
  final VoidCallback onTap;

  /// 测试定位用的 key（例如 `config-import-toggle`）。
  final String? keyValue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final value = keyValue;
    return InkWell(
      key: value == null ? null : ValueKey(value),
      onTap: onTap,
      borderRadius: AppRadius.smAll,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Text(title, style: theme.textTheme.titleMedium),
            const Spacer(),
            Text(
              expanded ? '收起' : '展开',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              expanded ? Icons.expand_less : Icons.expand_more,
              size: 20,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

/// 备用地址条目（每个地址独立控制文本与焦点）。
class _BackupAddressEntry {
  _BackupAddressEntry(String initialText)
    : controller = TextEditingController(text: initialText),
      focusNode = FocusNode();

  final TextEditingController controller;
  final FocusNode focusNode;

  void dispose() {
    controller.dispose();
    focusNode.dispose();
  }
}

class _BackupAddressListController extends ChangeNotifier {
  _BackupAddressListController([Iterable<String> initial = const []]) {
    for (final url in normalizeConfigAddresses(initial)) {
      _entries.add(_BackupAddressEntry(url));
    }
  }

  final List<_BackupAddressEntry> _entries = [];
  bool _disposed = false;
  List<_BackupAddressEntry> get entries => List.unmodifiable(_entries);

  void _focus(_BackupAddressEntry entry) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !_entries.contains(entry)) return;
      entry.focusNode.requestFocus();
      final context = entry.focusNode.context;
      if (context != null) {
        unawaited(Scrollable.ensureVisible(context, alignment: 0.5));
      }
    });
  }

  void addEmpty() {
    for (final entry in _entries) {
      if (entry.controller.text.trim().isEmpty) {
        _focus(entry);
        return;
      }
    }
    final entry = _BackupAddressEntry('');
    _entries.add(entry);
    notifyListeners();
    _focus(entry);
  }

  void removeAt(int index) {
    if (index < 0 || index >= _entries.length) return;
    final removed = _entries.removeAt(index);
    notifyListeners();
    WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
    if (_entries.isNotEmpty) {
      _focus(_entries[index.clamp(0, _entries.length - 1)]);
    }
  }

  void moveBy(int index, int delta) {
    final destination = index + delta;
    if (index < 0 ||
        index >= _entries.length ||
        destination < 0 ||
        destination >= _entries.length) {
      return;
    }
    final entry = _entries.removeAt(index);
    _entries.insert(destination, entry);
    notifyListeners();
    _focus(entry);
  }

  void paste(int index, String value) {
    if (index < 0 || index >= _entries.length) return;
    if (!value.contains('\n') && !value.contains('\r')) return;
    final lines = value
        .split(RegExp(r'\r\n|\r|\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    final entry = _entries[index];
    if (lines.isEmpty) {
      entry.controller.clear();
      return;
    }
    entry.controller.value = TextEditingValue(
      text: lines.first,
      selection: TextSelection.collapsed(offset: lines.first.length),
    );
    if (lines.length > 1) {
      var insertAt = index + 1;
      for (final extra in lines.skip(1)) {
        _entries.insert(insertAt++, _BackupAddressEntry(extra));
      }
      notifyListeners();
      _focus(entry);
    }
  }

  void clear() {
    if (_entries.isEmpty) return;
    final removed = List<_BackupAddressEntry>.from(_entries);
    _entries.clear();
    notifyListeners();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final entry in removed) {
        entry.dispose();
      }
    });
  }

  List<String> resolve({String primary = ''}) => normalizeConfigBackupAddresses(
    primary,
    _entries.map((entry) => entry.controller.text),
  );

  @override
  void dispose() {
    _disposed = true;
    for (final entry in _entries) {
      entry.dispose();
    }
    _entries.clear();
    super.dispose();
  }
}

class _BackupAddressEditor extends StatelessWidget {
  const _BackupAddressEditor({
    required this.controller,
    required this.keyPrefix,
    this.enabled = true,
    this.readOnlyHint,
  });

  final _BackupAddressListController controller;
  final String keyPrefix;
  final bool enabled;
  final String? readOnlyHint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      key: ValueKey(keyPrefix),
      listenable: controller,
      builder: (context, _) {
        final entries = controller.entries;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('备用地址', style: theme.textTheme.labelLarge),
                ),
                if (enabled)
                  TextButton.icon(
                    key: ValueKey('$keyPrefix-add'),
                    onPressed: controller.addEmpty,
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('添加地址'),
                  ),
              ],
            ),
            Text(
              !enabled && readOnlyHint != null
                  ? readOnlyHint!
                  : '可选。主地址失效时按顺序尝试，直到成功或全部尝试完毕。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            for (var i = 0; i < entries.length; i++) ...[
              const SizedBox(height: AppSpace.sm),
              Row(
                key: ObjectKey(entries[i]),
                children: [
                  SizedBox(
                    width: 24,
                    child: Text(
                      '${i + 1}',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpace.xs),
                  Expanded(
                    child: TextField(
                      key: ValueKey('$keyPrefix-row-$i'),
                      controller: entries[i].controller,
                      focusNode: entries[i].focusNode,
                      enabled: enabled,
                      minLines: 1,
                      maxLines: 2,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.done,
                      autocorrect: false,
                      enableSuggestions: false,
                      onChanged: (value) => controller.paste(i, value),
                      onEditingComplete: () {
                        if (i + 1 < entries.length) {
                          entries[i + 1].focusNode.requestFocus();
                        } else {
                          controller.addEmpty();
                        }
                      },
                      decoration: InputDecoration(
                        labelText: '备用地址 ${i + 1}',
                        hintText: 'https://example.com/config.json',
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpace.md,
                          vertical: AppSpace.md,
                        ),
                      ),
                    ),
                  ),
                  if (enabled) ...[
                    const SizedBox(width: AppSpace.xs),
                    IconButton(
                      key: ValueKey('$keyPrefix-up-$i'),
                      tooltip: '上移备用地址 ${i + 1}',
                      visualDensity: VisualDensity.compact,
                      onPressed: i == 0 ? null : () => controller.moveBy(i, -1),
                      icon: const Icon(Icons.keyboard_arrow_up, size: 18),
                    ),
                    IconButton(
                      key: ValueKey('$keyPrefix-down-$i'),
                      tooltip: '下移备用地址 ${i + 1}',
                      visualDensity: VisualDensity.compact,
                      onPressed: i == entries.length - 1
                          ? null
                          : () => controller.moveBy(i, 1),
                      icon: const Icon(Icons.keyboard_arrow_down, size: 18),
                    ),
                    IconButton(
                      key: ValueKey('$keyPrefix-remove-$i'),
                      tooltip: '移除备用地址 ${i + 1}',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => controller.removeAt(i),
                      icon: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

/// 编辑弹窗的返回值。
class _EditResult {
  const _EditResult({
    required this.name,
    required this.origin,
    required this.backupUrls,
  });

  final String name;
  final String origin;
  final List<String> backupUrls;
}

/// 配置编辑弹窗：名称 + 源地址。
///
/// 桥接源（`bridgeInterfaceKey` 非空）的地址是安卓设备网关地址，改它没有意义
/// 也不受 PC 控制，因此只给它改名权限。
///
/// **控制器交给 StatefulWidget 自己管**（不在这里 new/dispose）：
/// `showDialog` 的 future 在路由**开始退场**时就完成，若那时 dispose 控制器，
/// 退场动画里的 `TextField` 会访问已释放的 `EditableTextState`，测试直接抛
/// "Looking up a deactivated widget's ancestor is unsafe"。
Future<_EditResult?> _showEditConfigDialog(
  BuildContext context,
  ConfigRecord record,
) {
  return showGlassDialog<_EditResult>(
    context: context,
    builder: (dialogContext) => _EditConfigDialog(record: record),
  );
}

class _EditConfigDialog extends StatefulWidget {
  const _EditConfigDialog({required this.record});

  final ConfigRecord record;

  @override
  State<_EditConfigDialog> createState() => _EditConfigDialogState();
}

class _EditConfigDialogState extends State<_EditConfigDialog> {
  late final TextEditingController _name;
  late final TextEditingController _origin;
  late final _BackupAddressListController _backups;

  bool get _isBridge => widget.record.bridgeInterfaceKey.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.record.name);
    _origin = TextEditingController(text: widget.record.origin);
    _backups = _BackupAddressListController(widget.record.backupUrls);
  }

  @override
  void dispose() {
    _name.dispose();
    _origin.dispose();
    _backups.dispose();
    super.dispose();
  }

  void _submit() {
    final origin = _origin.text.trim();
    Navigator.of(context).pop(
      _EditResult(
        name: _name.text.trim(),
        origin: origin,
        backupUrls: _backups.resolve(primary: origin),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GlassAlertDialog(
      constraints: const BoxConstraints(maxWidth: 568),
      key: const ValueKey('config-edit-dialog'),
      title: const Text('编辑配置'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('config-edit-name'),
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(labelText: '配置名称'),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('config-edit-origin'),
                controller: _origin,
                enabled: !_isBridge,
                maxLines: 3,
                minLines: 1,
                decoration: InputDecoration(
                  labelText: '配置源地址',
                  helperText: _isBridge
                      ? '地址由安卓设备决定，不能在这里修改'
                      : '改地址会立即按新地址重新拉取，失败则保留原配置',
                  helperMaxLines: 2,
                ),
              ),
              const SizedBox(height: 12),
              _BackupAddressEditor(
                controller: _backups,
                keyPrefix: 'config-edit-backups',
                enabled: !_isBridge,
                readOnlyHint: '备用地址由安卓设备管理。',
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('config-edit-save'),
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _SavedConfigs extends StatelessWidget {
  const _SavedConfigs({
    required this.state,
    required this.busyIds,
    required this.busyAll,
    required this.onActivate,
    required this.onDelete,
    required this.onEdit,
    required this.onRefresh,
    required this.onRefreshAll,
    required this.onCopyOrigin,
    required this.onRunOnAndroid,
    required this.onRunOnPc,
  });

  final AppState state;

  /// 正在刷新的记录 id（行内显示忙碌态并禁用按钮）。
  final Set<int> busyIds;

  /// 「全部刷新」在途。
  final bool busyAll;

  final Future<void> Function(int id) onActivate;
  final Future<void> Function(int id) onDelete;
  final Future<void> Function(int id) onEdit;
  final Future<void> Function(int id) onRefresh;
  final Future<void> Function() onRefreshAll;
  final Future<void> Function(String value) onCopyOrigin;
  final Future<void> Function(int id) onRunOnAndroid;
  final Future<void> Function(int id) onRunOnPc;

  bool _canExecute(ConfigRecord record) {
    if (record.bridgeDevice.isNotEmpty ||
        record.bridgeInterfaceKey.isNotEmpty) {
      return false;
    }
    try {
      androidExecutionSnapshot(
        record.json,
        origin: record.origin,
        contentType: record.contentType ?? '',
      );
      return true;
    } on FormatException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final records = state.savedConfigs;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (records.isEmpty) {
      return const SliverToBoxAdapter(
        child: Align(alignment: Alignment.centerLeft, child: Text('还没有保存的配置。')),
      );
    }
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text('已保存的配置', style: theme.textTheme.titleMedium),
                  const Spacer(),
                  TextButton.icon(
                    key: const ValueKey('config-refresh-all'),
                    onPressed: busyAll ? null : onRefreshAll,
                    icon: busyAll
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh, size: 18),
                    label: Text(busyAll ? '刷新中…' : '全部刷新'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '点击任意一行即可切换配置。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
        SliverList.builder(
          itemCount: records.length,
          itemBuilder: (context, index) {
            final record = records[index];
            final busy = busyIds.contains(record.id);
            return ListTile(
              key: ValueKey('config-row-${record.id}'),
              dense: true,
              selected: record.isActive,
              // 当前生效项再点一次没有意义，置空让指针反馈也不出现。
              onTap: record.isActive ? null : () => onActivate(record.id),
              title: Row(
                children: [
                  Flexible(child: Text(record.name)),
                  if (state.androidExecutionLabelForRecord(record) !=
                      '桌面运行') ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: TagChip(
                        keyValue: 'config-android-badge-${record.id}',
                        label: state.androidExecutionLabelForRecord(record),
                      ),
                    ),
                  ],
                  if (record.isActive) ...[
                    const SizedBox(width: 8),
                    TagChip(
                      keyValue: 'config-active-badge-${record.id}',
                      label: '使用中',
                      emphasized: true,
                    ),
                  ],
                ],
              ),
              // 用 Text 而不是 SelectableText：可选文本自带手势识别，
              // 会和整行的 onTap 抢点击——实测点副标题区域切不动配置，
              // 而那块正是用户抱怨「能点的区域太小」的地方。
              subtitle: ConfigSourceStatusView(
                key: ValueKey('config-list-source-${record.id}'),
                record: record,
                metadata: _configRowMetadata(record, nowMs: nowMs),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (busy)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 26),
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else ...[
                    IconButton(
                      key: ValueKey('config-edit-${record.id}'),
                      tooltip: '编辑名称与地址',
                      onPressed: () => onEdit(record.id),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                    ),
                    IconButton(
                      key: ValueKey('config-refresh-${record.id}'),
                      tooltip: '重新拉取该配置的站点',
                      onPressed: () => onRefresh(record.id),
                      icon: const Icon(Icons.refresh, size: 18),
                    ),
                  ],
                  MenuAnchor(
                    style: const MenuStyle(
                      backgroundColor: WidgetStatePropertyAll(
                        Colors.transparent,
                      ),
                      surfaceTintColor: WidgetStatePropertyAll(
                        Colors.transparent,
                      ),
                      elevation: WidgetStatePropertyAll(0),
                      padding: WidgetStatePropertyAll(EdgeInsets.zero),
                    ),
                    builder: (context, menu, _) => IconButton(
                      key: ValueKey('config-menu-${record.id}'),
                      tooltip: '更多',
                      icon: const Icon(Icons.more_vert),
                      onPressed: busy
                          ? null
                          : () {
                              if (menu.isOpen) {
                                menu.close();
                              } else {
                                menu.open();
                              }
                            },
                    ),
                    menuChildren: [
                      GlassPane(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpace.xs,
                        ),
                        borderRadius: AppRadius.mdAll,
                        child: Material(
                          type: MaterialType.transparency,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              MenuItemButton(
                                onPressed: () => onCopyOrigin(record.origin),
                                child: const Text('复制来源地址'),
                              ),
                              MenuItemButton(
                                onPressed: () => onDelete(record.id),
                                child: const Text('删除'),
                              ),
                              if (_canExecute(record))
                                MenuItemButton(
                                  onPressed: () => onRunOnAndroid(record.id),
                                  child: const Text('在安卓环境运行此配置'),
                                ),
                              if (state.androidExecutionForRecord(record) !=
                                  null)
                                MenuItemButton(
                                  onPressed: () => onRunOnPc(record.id),
                                  child: const Text('切回桌面运行'),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

/// 安卓设备接入与同步设置页（`docs/phase5/design/02` §5、设计文档 §28）。
///
/// 三条不可退让的 UI 约定（P3）：
/// 1. 同步相关开关**全部默认关闭**，开启服务端前必须展示 [SyncState.serverBindHint]；
/// 2. 导入站点**不切换**当前配置（`design/00` Q10），文案必须说清这一点；
/// 3. 失败必须按类别展示（P5）：403/404/超时/空结果不得折叠成"0 个站点"或"成功"。
class AndroidSettingsPage extends StatefulWidget {
  const AndroidSettingsPage({super.key, required this.state});

  final AppState state;

  @override
  State<AndroidSettingsPage> createState() => _AndroidSettingsPageState();
}

class _AndroidSettingsPageState extends State<AndroidSettingsPage> {
  final TextEditingController _address = TextEditingController();

  // ---- 已连接安卓环境（ADB）-----------------------------------------------
  //
  // 错误/提示是**页面本地**的：同步层的 `lastError`/`notice` 是私有的、且语义
  // 属于「设备接入/同步」，把 ADB 表单的失败塞进去会让两种操作互相顶掉。
  final TextEditingController _adbTarget = TextEditingController();
  final TextEditingController _adbPath = TextEditingController();
  final TextEditingController _adbEmulatorPath = TextEditingController();
  final TextEditingController _adbAvdHome = TextEditingController();
  AndroidAdbMode _adbMode = AndroidAdbMode.network;
  bool _adbBusy = false;
  AppError? _adbError;
  String? _adbNotice;

  SyncState get _sync => widget.state.syncState;
  late final LanMeshSync _mesh = widget.state.lanMesh;

  @override
  void initState() {
    super.initState();
    _sync.addListener(_onSyncChanged);
  }

  void _onSyncChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _mesh.cancel();
    _sync.removeListener(_onSyncChanged);
    _address.dispose();
    _adbTarget.dispose();
    _adbPath.dispose();
    _adbEmulatorPath.dispose();
    _adbAvdHome.dispose();
    super.dispose();
  }

  Future<void> _probe() async {
    final value = _address.text.trim();
    if (value.isEmpty) {
      _sync.clearMessages();
      return;
    }
    await _sync.probe(value);
  }

  Future<void> _scan() => _sync.scan();

  // ---- 已连接安卓环境（ADB）：表单动作 ------------------------------------

  String get _adbTargetHint => switch (_adbMode) {
    AndroidAdbMode.network => '例如 192.168.50.3:5555（缺端口按 5555）',
    AndroidAdbMode.device => 'adb devices 里的序列号，例如 emulator-5554',
    AndroidAdbMode.avd => '已安装 AVD 的精确名称，例如 Pixel_7_API_34',
  };

  static String _adbModeLabel(AndroidAdbMode mode) => switch (mode) {
    AndroidAdbMode.network => '网络',
    AndroidAdbMode.device => '设备序列号',
    AndroidAdbMode.avd => '已有 AVD',
  };

  static String _adbConnectionLabel(AndroidConnectionRecord record) {
    final name = record.name.trim();
    final target = record.profile.target;
    return name.isEmpty ? target : '$name（$target）';
  }

  void _setAdbMode(AndroidAdbMode mode) {
    if (_adbMode == mode) return;
    setState(() {
      _adbMode = mode;
      _adbError = null;
      _adbNotice = null;
    });
  }

  /// 跑一次 ADB 表单动作：失败分类留在页面本地，绝不动同步层的错误位。
  Future<void> _runAdb(Future<void> Function() action) async {
    if (_adbBusy) return;
    setState(() {
      _adbBusy = true;
      _adbError = null;
      _adbNotice = null;
    });
    try {
      await action();
    } on AppError catch (error) {
      if (mounted) setState(() => _adbError = error);
    } catch (error) {
      if (mounted) {
        setState(
          () => _adbError = AppError(
            AppErrorKind.bridgeUnreachable,
            '$error',
            cause: error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _adbBusy = false);
    }
  }

  Future<void> _adbConnect() => _runAdb(() async {
    final target = _adbTarget.text.trim();
    if (target.isEmpty) {
      throw AppError(
        AppErrorKind.bridgeUnreachable,
        '请先填写 ADB 目标（网络地址 / 设备序列号 / AVD 名称）',
      );
    }
    if (_adbMode == AndroidAdbMode.network && target.contains('://')) {
      // 上面那个输入框收的就是 HTTP 网关地址，两个框挨着，写错几乎必然发生；
      // 这里给出定向文案，而不是让描述层抛一句「名称无效」。
      throw AppError(
        AppErrorKind.bridgeUnreachable,
        '这里要填安卓的 ADB 地址（主机:端口，例如 192.168.50.3:5555），'
        '不是 HTTP 网关地址；已有的 HTTP 地址请用上面的「接入设备」',
      );
    }
    final AndroidAdbProfile profile;
    try {
      profile = AndroidAdbProfile(
        mode: _adbMode,
        target: target,
        adbPath: _adbPath.text.trim(),
        emulatorPath: _adbEmulatorPath.text.trim(),
        avdHome: _adbAvdHome.text.trim(),
      );
    } on FormatException catch (error) {
      throw AppError(AppErrorKind.bridgeUnreachable, error.message);
    }
    final device = await widget.state.connectAndroidEnvironment(profile);
    if (!mounted) return;
    setState(() => _adbNotice = '已连接 ${device.name}，并按管理型导入该设备的安卓源');
  });

  Future<void> _adbListDevices() => _runAdb(() async {
    final devices = await widget.state.listAndroidAdbDevices(
      adbPath: _adbPath.text.trim(),
    );
    if (!mounted) return;
    if (devices.isEmpty) {
      setState(() => _adbNotice = '没有发现已连接的设备。列表只读已运行的 ADB 服务，不会替你启动它。');
      return;
    }
    setState(() {
      _adbMode = AndroidAdbMode.device;
      _adbTarget.text = devices.first;
      _adbNotice = '发现 ${devices.length} 台设备：${devices.join('、')}';
    });
  });

  Future<void> _adbListAvds() => _runAdb(() async {
    final avds = await widget.state.listAndroidAdbAvds(
      adbPath: _adbPath.text.trim(),
      emulatorPath: _adbEmulatorPath.text.trim(),
      avdHome: _adbAvdHome.text.trim(),
    );
    if (!mounted) return;
    if (avds.isEmpty) {
      setState(() => _adbNotice = '没有找到已安装的 AVD（需要本机已有的 emulator 与 AVD 目录）');
      return;
    }
    setState(() {
      _adbMode = AndroidAdbMode.avd;
      _adbTarget.text = avds.first;
      _adbNotice = '发现 ${avds.length} 个 AVD：${avds.join('、')}';
    });
  });

  Future<void> _adbReconnect(AndroidConnectionRecord record) =>
      _runAdb(() async {
        final ok = await widget.state.reconnectAndroidEnvironment(
          record.connectionKey,
        );
        if (!mounted) return;
        setState(() {
          _adbNotice = ok
              ? '已重连 ${_adbConnectionLabel(record)}，并刷新该设备的安卓源'
              : '已重连，但刷新安卓源失败：'
                    '${widget.state.syncState.lastError?.message ?? '未知原因'}';
        });
      });

  Future<void> _adbForget(AndroidConnectionRecord record) => _runAdb(() async {
    await widget.state.forgetAndroidConnection(record.connectionKey);
    if (!mounted) return;
    setState(() => _adbNotice = '已忘记该环境（已导入的记录不受影响）');
  });

  /// 从历史一键重连：先探测，探到就自动导入站点（用户点「接入」就是想用上）。
  Future<void> _reconnect(DeviceHistoryEntry entry) async {
    _address.text = entry.address;
    final device = await _sync.probe(entry.address);
    if (!mounted || device == null) return;
    await _import(device);
  }

  /// 导入站点，并在成功后询问是否切换到该配置。
  ///
  /// 为什么要有这一步：导入受 Q10 约束**不**切换当前配置（不静默抢走用户正在用的
  /// 配置是对的），但用户点「导入站点」的意图通常就是「我要用这台设备的站源」。
  /// 原先导入完就停在原地，用户得自己回配置页再点一次「启用」——多一次无意义的
  /// 导航（用户反馈 2026-10-09）。现在导入成功后弹确认框，用户一键切换。
  ///
  /// 两种情形**不弹框**（避免无意义的打扰）：
  /// - 刚导入的记录已是当前配置（无需切换）；
  /// - 当前配置本来就指向**同一台设备**（只是重复导入刷新站点，没有可切的东西）。
  Future<void> _import(AndroidDevice device) async {
    final state = widget.state;
    final ok = await _sync.importSites(device.reachableBase);
    if (!mounted) return;
    if (!ok) return;

    final recordIds = _sync.importRecordIds;
    if (recordIds.isEmpty) return;
    // 单源时沿用原来的「是否切换」确认框；多源时让用户挑一个（或都不切）。
    final recordId = recordIds.length == 1
        ? recordIds.first
        : await _pickImportedSource(device, recordIds);
    if (!mounted || recordId == null) return;

    final active = state.activeRecord;
    if (active?.id == recordId) return;

    final liveCount = state.configs
        .where((item) => item.id == recordId)
        .map((item) => item.liveCount)
        .firstOrNull;
    final record = state.configs
        .where((item) => item.id == recordId)
        .firstOrNull;
    final siteCount = record?.siteCount ?? 0;
    final confirmed = await showGlassDialog<bool>(
      context: context,
      builder: (context) => GlassAlertDialog(
        key: const ValueKey('bridge-switch-confirm'),
        title: const Text('已导入站点，是否切换到该配置？'),
        content: Text(
          '设备：${device.name}\n'
          '播放源：${record?.name ?? recordId}\n'
          '站点：$siteCount 个'
          '${liveCount == null || liveCount == 0 ? '' : '，直播源 $liveCount 个'}\n\n'
          '切换后浏览与直播将改用该播放源。当前配置不会被删除，可随时在配置页切回。',
        ),
        actions: [
          TextButton(
            key: const ValueKey('bridge-switch-cancel'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('稍后再说'),
          ),
          FilledButton(
            key: const ValueKey('bridge-switch-confirm-ok'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('切换'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await state.activateConfigRecord(recordId);
  }

  /// 多源导入后让用户挑一个源来切换（也可以先不切）。
  ///
  /// 返回 `null` 表示用户选择「先不切换」。
  Future<int?> _pickImportedSource(
    AndroidDevice device,
    List<int> recordIds,
  ) async {
    final state = widget.state;
    final records = [
      for (final id in recordIds)
        ...state.configs.where((item) => item.id == id),
    ];
    if (records.isEmpty) return null;
    return showGlassDialog<int>(
      context: context,
      builder: (context) => GlassAlertDialog(
        constraints: const BoxConstraints(maxWidth: 468),
        key: const ValueKey('bridge-source-picker'),
        title: Text('${device.name} 上有 ${records.length} 个播放源'),
        content: SizedBox(
          width: 420,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: records.length,
            itemBuilder: (context, index) {
              final record = records[index];
              return ListTile(
                key: ValueKey('bridge-source-pick-${record.id}'),
                dense: true,
                title: Text(record.name),
                subtitle: Text('站点 ${record.siteCount} 个'),
                trailing: record.isActive
                    ? const Text('当前')
                    : const Icon(Icons.chevron_right, size: 18),
                onTap: () => Navigator.of(context).pop(record.id),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('bridge-source-pick-later'),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('先不切换'),
          ),
        ],
      ),
    );
  }

  Future<bool> _pairSecurePeer({
    required String name,
    required String uuid,
    required String address,
  }) async {
    final sync = _sync;
    final paired = await showDialog<bool>(
      context: context,
      builder: (_) => LanSyncPairingDialog(
        targetName: name,
        probeFingerprint: () => sync.probeLanFingerprint(address),
        onCancel: () => unawaited(sync.revokeLanPairing(uuid)),
        pair: (fingerprint, code) async {
          if (!mounted) throw StateError('Pairing page disposed');
          await sync.pairLanPeer(
            deviceBase: address,
            targetUuid: uuid,
            fingerprint: fingerprint,
            code: code,
          );
          if (!mounted) {
            await sync.revokeLanPairing(uuid);
            throw StateError('Pairing page disposed');
          }
        },
      ),
    );
    if (!mounted) return false;
    return paired == true &&
        _sync.isLanPeerPaired(deviceBase: address, targetUuid: uuid);
  }

  Future<bool> _ensureSecurePeer(SyncPeer peer) async =>
      _sync.isLanPeerPaired(deviceBase: peer.address, targetUuid: peer.uuid) ||
      await _pairSecurePeer(
        name: peer.name,
        uuid: peer.uuid,
        address: peer.address,
      );

  Future<void> _push(SyncPeer peer) async {
    if (!_sync.pushEnabled) {
      await _sync.pushHistoryTo(peer);
      return;
    }
    if (!await _ensureSecurePeer(peer) || !mounted) return;
    if (!_sync.isLanPeerPaired(
      deviceBase: peer.address,
      targetUuid: peer.uuid,
    )) {
      return;
    }
    final result = await _sync.pushHistoryTo(peer);
    if (!mounted || result == null) return;
    showToast(result.describe(), kind: ToastKind.success);
  }

  Future<void> _pushKeep(SyncPeer peer) async {
    if (!_sync.pushEnabled) {
      await _sync.pushKeepTo(peer);
      return;
    }
    if (!await _ensureSecurePeer(peer) || !mounted) return;
    if (!_sync.isLanPeerPaired(
      deviceBase: peer.address,
      targetUuid: peer.uuid,
    )) {
      return;
    }
    final result = await _sync.pushKeepTo(peer);
    if (!mounted || result == null) return;
    showToast(result.describe(), kind: ToastKind.success);
  }

  Future<void> _toggleServer(bool value) async {
    if (value) {
      final confirmed = await showGlassDialog<bool>(
        context: context,
        builder: (context) => GlassAlertDialog(
          title: const Text('开启局域网同步服务'),
          // 只说"可以再开"，不能说成"推送已开启"：这一步只动同步服务语义。
          content: Text(
            '${_sync.serverBindHint}\n\n'
            '开启后可在下方「接收推送播放」里允许局域网设备把播放地址推给这台 PC；'
            '只做同步、不需要别人推给你播的用户不用开它。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('开启'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    await _sync.setServerEnabled(value);
  }

  /// 推送页地址行：开启接收推送后，手机要打开的地址（可选中 + 一键复制）。
  ///
  /// 地址为空（服务未在监听）时返回空列表：`pushPageUrl` 已用 `null` 表达了
  /// "现在没有可用地址"，UI 不再自造一行空占位。
  List<Widget> _receivePushAddress(ThemeData theme, SyncState sync) {
    final url = sync.pushPageUrl;
    if (!sync.receivePushEnabled || url == null || url.isEmpty) {
      return const [];
    }
    return [
      Padding(
        padding: const EdgeInsets.only(left: 16, right: 8),
        child: Row(
          children: [
            Expanded(
              child: SelectableText(
                url,
                key: const ValueKey('receive-push-url'),
                style: theme.textTheme.bodyMedium,
              ),
            ),
            IconButton(
              key: const ValueKey('receive-push-copy'),
              tooltip: '复制推送页地址',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () => Clipboard.setData(ClipboardData(text: url)),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(left: 16, right: 16, bottom: 8),
        child: Text(
          '手机和 PC 需在同一局域网；Windows 防火墙可能拦截，放行后手机才连得上。',
          style: theme.textTheme.bodySmall,
        ),
      ),
    ];
  }

  /// 「已连接安卓环境」分区：用本机已有的 ADB/SDK 接入现成的模拟器/真机/AVD。
  ///
  /// 与上下两个分区同构（SettingsSection / SettingsActions / 同样的 busy 行与
  /// Card+ListTile 提示），不新增设计 token；刻意不用不确定进度条——无限动画会
  /// 让 widget 测试的 `pumpAndSettle` 永不收敛（见上方 busy 行的注释）。
  Widget _adbSection(ThemeData theme) {
    final records = widget.state.androidConnections;
    return SettingsSection(
      title: '已连接安卓环境',
      description: '（用本机已有的 ADB 接入现成的模拟器/真机/AVD；连接成功后按管理型导入它的安卓源）',
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<AndroidAdbMode>(
              key: const ValueKey('android-adb-mode'),
              segments: [
                for (final mode in AndroidAdbMode.values)
                  ButtonSegment<AndroidAdbMode>(
                    value: mode,
                    label: Text(_adbModeLabel(mode)),
                  ),
              ],
              selected: {_adbMode},
              onSelectionChanged: _adbBusy
                  ? null
                  : (selection) => _setAdbMode(selection.first),
            ),
            const SizedBox(height: AppSpace.md),
            TextField(
              key: const ValueKey('android-adb-target'),
              controller: _adbTarget,
              decoration: InputDecoration(
                labelText: 'ADB 目标',
                hintText: _adbTargetHint,
              ),
              onSubmitted: (_) => _adbConnect(),
            ),
            const SizedBox(height: AppSpace.md),
            TextField(
              key: const ValueKey('android-adb-path'),
              controller: _adbPath,
              decoration: const InputDecoration(
                labelText: 'ADB 可执行文件（可选）',
                hintText: '留空则用已安装的 platform-tools',
              ),
            ),
            if (_adbMode == AndroidAdbMode.avd) ...[
              const SizedBox(height: AppSpace.md),
              TextField(
                key: const ValueKey('android-adb-emulator-path'),
                controller: _adbEmulatorPath,
                decoration: const InputDecoration(
                  labelText: 'emulator 可执行文件（可选）',
                  hintText: '留空则按 SDK 目录查找',
                ),
              ),
              const SizedBox(height: AppSpace.md),
              TextField(
                key: const ValueKey('android-adb-avd-home'),
                controller: _adbAvdHome,
                decoration: const InputDecoration(
                  labelText: 'AVD 目录（可选）',
                  hintText: '留空则用 ANDROID_AVD_HOME / 默认目录',
                ),
              ),
            ],
            const SizedBox(height: AppSpace.md),
            SettingsActions(
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('android-adb-list-devices'),
                  onPressed: _adbBusy ? null : _adbListDevices,
                  icon: const Icon(Icons.usb_outlined),
                  label: const Text('列出设备'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('android-adb-list-avds'),
                  onPressed: _adbBusy ? null : _adbListAvds,
                  icon: const Icon(Icons.devices_other_outlined),
                  label: const Text('列出 AVD'),
                ),
                FilledButton.icon(
                  key: const ValueKey('android-adb-connect'),
                  onPressed: _adbBusy ? null : _adbConnect,
                  icon: const Icon(Icons.link_outlined),
                  label: const Text('连接并导入'),
                ),
              ],
            ),
          ],
        ),
        if (_adbBusy) ...[
          const SizedBox(height: 8),
          const Row(
            children: [
              Icon(Icons.hourglass_top_outlined, size: 16),
              SizedBox(width: 8),
              Text('正在处理…'),
            ],
          ),
        ],
        if (_adbError != null) ...[
          const SizedBox(height: 8),
          Card(
            key: const ValueKey('android-adb-error'),
            color: theme.colorScheme.errorContainer,
            child: ListTile(
              leading: const Icon(Icons.error_outline),
              title: Text(_adbError!.userMessage),
              subtitle: Text('类别：${_adbError!.kind.name}'),
            ),
          ),
        ],
        if (_adbNotice != null) ...[
          const SizedBox(height: 8),
          SettingsGlassCard(
            key: const ValueKey('android-adb-notice'),
            child: ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text(_adbNotice!),
            ),
          ),
        ],
        const SizedBox(height: AppSpace.sm),
        if (records.isEmpty)
          const Text('还没有保存的安卓环境。')
        else
          for (final record in records)
            ListTile(
              key: ValueKey('android-adb-saved-${record.connectionKey}'),
              dense: true,
              leading: const Icon(Icons.phonelink_setup_outlined),
              title: Text(_adbConnectionLabel(record)),
              subtitle: Text(
                '${_adbModeLabel(record.profile.mode)}'
                '${record.deviceUuid.isEmpty ? '' : ' · 已绑定设备'}',
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    key: ValueKey(
                      'android-adb-saved-reconnect-${record.connectionKey}',
                    ),
                    onPressed: _adbBusy ? null : () => _adbReconnect(record),
                    child: const Text('重连'),
                  ),
                  IconButton(
                    key: ValueKey(
                      'android-adb-saved-forget-${record.connectionKey}',
                    ),
                    tooltip: '忘记该环境',
                    onPressed: _adbBusy ? null : () => _adbForget(record),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sync = _sync;
    return SettingsRouteScaffold(
      title: const Text('安卓设备接入'),
      wallpaperUrl: widget.state.config?.wallpaper,
      body: ListView(
        key: const ValueKey('android-bridge'),
        padding: formPagePadding(context),
        children: [
          SettingsSection(
            title: '设备接入',
            children: [
              Text(
                '接入安卓的 T4 网关可以间接使用安卓上的全部站源（含 T3 爬虫、网盘、猫源），'
                'PC 不复制这些爬虫，只做 HTTP 客户端。',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const ValueKey('android-device-input'),
                    controller: _address,
                    decoration: const InputDecoration(
                      labelText: '手动输入地址',
                      hintText: '例如 192.168.50.9:9978',
                    ),
                    onSubmitted: (_) => _probe(),
                  ),
                  const SizedBox(height: AppSpace.md),
                  SettingsActions(
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('android-device-add'),
                        onPressed: sync.busy ? null : _probe,
                        icon: const Icon(Icons.cable_outlined),
                        label: const Text('接入设备'),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('android-scan'),
                        onPressed: sync.busy ? null : _scan,
                        icon: const Icon(Icons.wifi_find_outlined),
                        label: const Text('扫描局域网'),
                      ),
                    ],
                  ),
                ],
              ),
              if (sync.scanTotal > 0) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(value: sync.scanDone / sync.scanTotal),
                const SizedBox(height: 4),
                Text('已扫描 ${sync.scanDone}/${sync.scanTotal}'),
              ],
              if (sync.busy) ...[
                const SizedBox(height: 8),
                // 刻意不用 `LinearProgressIndicator`：不确定进度条是无限动画，
                // 会让 widget 测试的 `pumpAndSettle` 永不收敛，也会让低配机器
                // 持续重绘。文字提示已经足够。
                const Row(
                  children: [
                    Icon(Icons.hourglass_top_outlined, size: 16),
                    SizedBox(width: 8),
                    Text('正在处理…'),
                  ],
                ),
              ],
              if (sync.lastError != null) ...[
                const SizedBox(height: 8),
                Card(
                  key: const ValueKey('android-error'),
                  color: theme.colorScheme.errorContainer,
                  child: ListTile(
                    leading: const Icon(Icons.error_outline),
                    title: Text(sync.lastError!.userMessage),
                    subtitle: Text('类别：${sync.lastError!.kind.name}'),
                  ),
                ),
              ],
              if (sync.notice != null) ...[
                const SizedBox(height: 8),
                SettingsGlassCard(
                  key: const ValueKey('android-notice'),
                  child: ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(sync.notice!),
                  ),
                ),
              ],
            ],
          ),
          _adbSection(theme),
          SettingsSection(
            title: '最近接入',
            description: '（点一下就重新接入，不用再输地址）',
            children: [
              if (sync.deviceHistory.isEmpty)
                const Text('还没有接入过设备。')
              else
                for (final entry in sync.deviceHistory)
                  ListTile(
                    key: ValueKey('bridge-history-${entry.uuid}'),
                    dense: true,
                    leading: const Icon(Icons.history),
                    title: Text(entry.name),
                    subtitle: Text(entry.address),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          key: ValueKey('bridge-history-connect-${entry.uuid}'),
                          onPressed: sync.busy ? null : () => _reconnect(entry),
                          child: const Text('接入'),
                        ),
                        IconButton(
                          key: ValueKey('bridge-history-forget-${entry.uuid}'),
                          tooltip: '从历史中删除',
                          onPressed: sync.busy
                              ? null
                              : () => _sync.forgetDevice(entry.uuid),
                          icon: const Icon(Icons.close, size: 18),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
          SettingsSection(
            title: '安卓设备',
            children: [
              if (sync.devices.isEmpty)
                const Text('尚未接入设备：可手动输入地址，或扫描局域网。')
              else
                for (final device in sync.devices) _deviceCard(theme, device),
            ],
          ),
          SettingsSection(
            title: '同步设置',
            children: [
              SwitchListTile(
                key: const ValueKey('android-sync-server'),
                title: const Text('接收安卓推送（本机服务端）'),
                subtitle: Text(
                  sync.serverRunning
                      ? '正在监听 ${sync.serverBaseUrl}（仅接受已授权对端）'
                      : '默认关闭：开启后同局域网设备可访问本机',
                ),
                value: sync.serverEnabled,
                onChanged: sync.busy ? null : _toggleServer,
              ),
              // 只读状态层：关闭服务时接收推送由 `SyncState` 一并落下去，
              // 页面自己存一个 bool 就会出现"看起来还开着、手机却连不上"。
              SwitchListTile(
                key: const ValueKey('android-receive-push'),
                title: const Text('接收推送播放'),
                subtitle: const Text(
                  '默认关闭：开启后局域网内任何设备都能把播放地址推给这台 PC'
                  '（安卓 App 的推送/投屏入口可直接选这台 PC，'
                  '手机浏览器打开下面的地址也行）；只接受私有网段来源；'
                  '只同步不推送的用户可只开上面的服务开关。',
                ),
                value: sync.receivePushEnabled,
                onChanged: sync.busy
                    ? null
                    : (value) => sync.setReceivePushEnabled(value),
              ),
              ..._receivePushAddress(theme, sync),
              SwitchListTile(
                key: const ValueKey('android-sync-push'),
                title: const Text('向安卓推送'),
                subtitle: const Text('手动历史/收藏仅经屏幕核对后的固定证书 TLS 发送；重启后需重新配对'),
                value: sync.pushEnabled,
                onChanged: sync.busy ? null : sync.setPushEnabled,
              ),
              SwitchListTile(
                key: const ValueKey('android-sync-settings'),
                title: const Text('同步设置项（当前安全阶段不可用）'),
                subtitle: const Text('Stage1 明确拒绝设置/备份发送，不会传输凭据'),
                value: sync.settingsSyncEnabled,
                onChanged: sync.busy ? null : sync.setSettingsSyncEnabled,
              ),
              if (sync.lastStats != null) ...[
                const SizedBox(height: 8),
                SelectableText(
                  '最近一次同步：${sync.lastStats!.describe()}',
                  key: const ValueKey('sync-stats'),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              '安全发送仅支持手动历史与收藏；不同应用版本可按现有 APK 配对契约互通。PC 接收服务和实时同步尚未升级为固定证书 TLS，设置/备份与能力协商不包含在本阶段。',
            ),
          ),
          SettingsSection(
            title: '实时同步',
            children: _realtimeSection(theme, sync),
          ),
          SettingsSection(title: '手动操作', children: _manualSection(theme, sync)),
          LanMeshSection(
            state: widget.state,
            mesh: _mesh,
            synchronize: _mesh.synchronize,
            cancel: _mesh.cancel,
          ),
          SettingsSection(
            title: '已授权对端',
            children: [
              if (sync.peers.isEmpty)
                const Text('尚未授权任何对端：安卓推送历史前需先在此授权。')
              else
                for (final peer in sync.peers) _peerTile(theme, peer),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          SelectableText(
            '本机设备标识：${sync.maskedDeviceUuid}（${sync.deviceName}）',
            style: theme.textTheme.bodySmall,
          ),
          SelectableText(
            '设置文件：${sync.settingsPath}',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  /// 「实时同步」区块（`design/01` §6.1、§7.2）。
  ///
  /// 全部默认**关闭**（P3）。每一条披露都对应一个具体、可行动的事实：
  /// 不说清楚用户只能猜。
  List<Widget> _realtimeSection(ThemeData theme, SyncState sync) {
    final realtime = sync.realtime;
    final snapshot = sync.realtimeSnapshot;
    final blocking = sync.busy;
    final subDisabled = blocking || !realtime.enabled;
    return [
      Text(
        '开启后按周期把安卓的观影记录拉到本机，并用心跳判断安卓是否还在线'
        '（默认关闭：每个方向都需要你显式开启）。',
        style: theme.textTheme.bodySmall,
      ),
      SwitchListTile(
        key: const ValueKey('realtime-enabled'),
        title: const Text('开启实时同步'),
        subtitle: const Text('关闭后定时器与心跳全部停止，子开关的选择会保留'),
        value: realtime.enabled,
        onChanged: blocking ? null : sync.setRealtimeEnabled,
      ),
      SwitchListTile(
        key: const ValueKey('realtime-pull'),
        title: const Text('实时拉取（PC → 安卓）'),
        subtitle: Text(
          realtime.pollAllSites
              ? '每 ${realtime.intervalSeconds}s 轮询全部站点'
              : '每 ${realtime.intervalSeconds}s 轮询最近活跃的 20 个站点',
        ),
        value: realtime.pullEnabled,
        onChanged: subDisabled ? null : sync.setRealtimePull,
      ),
      SwitchListTile(
        key: const ValueKey('realtime-push'),
        title: const Text('实时推送（安卓 → PC）'),
        subtitle: const Text('需本机服务端在听：开启时会自动拉起（否则安卓拉不到）'),
        value: realtime.pushEnabled,
        onChanged: subDisabled ? null : sync.setRealtimePush,
      ),
      SwitchListTile(
        key: const ValueKey('realtime-settings'),
        title: const Text('设置实时同步（含凭据）'),
        subtitle: const Text('将以明文 HTTP 在局域网传输 API Key，需先开启下方「同步设置项」'),
        value: realtime.settingsEnabled,
        onChanged: subDisabled ? null : sync.setRealtimeSettings,
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Wrap(
          spacing: AppSpace.md,
          runSpacing: AppSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('轮询周期'),
            SettingsDropdown<int>(
              key: const ValueKey('realtime-interval'),
              value: realtime.intervalSeconds,
              onChanged: subDisabled
                  ? null
                  : (value) {
                      if (value != null) {
                        sync.setRealtimeIntervalSeconds(value);
                      }
                    },
              items: [
                for (final seconds in realtimeIntervalChoices)
                  DropdownMenuItem(value: seconds, child: Text('$seconds s')),
              ],
            ),
            Text(
              '心跳 ${realtime.heartbeatSeconds}s',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
      CheckboxListTile(
        key: const ValueKey('realtime-poll-all-sites'),
        dense: true,
        title: const Text('轮询全部站点'),
        subtitle: const Text('默认只轮询最近活跃的 20 个（更省电，也更准）'),
        value: realtime.pollAllSites,
        onChanged: subDisabled
            ? null
            : (value) => sync.setRealtimePollAllSites(value ?? false),
      ),
      if (snapshot != null) ...[
        SelectableText(
          key: const ValueKey('realtime-status'),
          '状态：${_realtimeStateText(snapshot)}',
          style: theme.textTheme.bodySmall,
        ),
        if (snapshot.lastPoll != null)
          SelectableText(
            key: const ValueKey('realtime-last-pull'),
            '最近一次：${_pullSummary(snapshot.lastPoll!)}',
            style: theme.textTheme.bodySmall,
          ),
        if (snapshot.needsUserAttention)
          Card(
            key: const ValueKey('realtime-attention'),
            color: theme.colorScheme.errorContainer,
            child: ListTile(
              leading: const Icon(Icons.warning_amber_outlined),
              title: const Text('自动同步已停止（重试不会自动恢复）'),
              subtitle: Text(snapshot.lastError?.userMessage ?? '点「立即重连」重新检测'),
              trailing: TextButton(
                key: const ValueKey('realtime-retry'),
                onPressed: blocking ? null : sync.retryRealtimeNow,
                child: const Text('立即重连'),
              ),
            ),
          ),
      ],
      // 披露（`design/01` §7.2）：每条都对应一个具体、可行动的事实。
      //
      // 降级/不支持这两条读的是**状态层**而不是引擎快照：手动拉取用的是
      // 临时引擎，快照不会留存，但披露必须照样上屏（P5）。
      if (sync.realtimeDegradedSites.isNotEmpty)
        SelectableText(
          key: const ValueKey('realtime-disclosure-degraded'),
          '本周期 ${sync.realtimeDegradedSites.length} 个站点只能读到「正在播放」的记录'
          '（安卓的读取接口不返回整站历史，请升级安卓端）。',
          style: theme.textTheme.bodySmall,
        ),
      if (sync.realtimePullCapability == RealtimePullCapability.unsupported)
        SelectableText(
          key: const ValueKey('realtime-disclosure-unsupported'),
          '安卓端不支持历史读取接口（路径 A 不可用，请升级安卓端）。',
          style: theme.textTheme.bodySmall,
        ),
      if (snapshot?.peerState == RealtimePeerState.serviceStopped)
        SelectableText(
          key: const ValueKey('realtime-disclosure-service-stopped'),
          '安卓的局域网服务未运行：请在安卓打开「管理页」并保持运行。',
          style: theme.textTheme.bodySmall,
        ),
      if (snapshot?.peerState == RealtimePeerState.peerFrozen)
        SelectableText(
          key: const ValueKey('realtime-disclosure-peer-frozen'),
          '安卓进程被系统冻结：请在安卓设置中允许本应用后台运行（电池 → 不受限制）。',
          style: theme.textTheme.bodySmall,
        ),
      if (snapshot?.backgroundGuide != null)
        SelectableText(
          key: const ValueKey('realtime-disclosure-background-guide'),
          '安卓提示：${snapshot!.backgroundGuide}',
          style: theme.textTheme.bodySmall,
        ),
      if (realtime.settingsEnabled)
        SelectableText(
          key: const ValueKey('realtime-disclosure-plaintext'),
          '已开启设置实时同步：API Key 等凭据将以明文 HTTP 在局域网传输。',
          style: theme.textTheme.bodySmall,
        ),
    ];
  }

  /// 「手动操作」区块（`design/01` §4.4、§4.5、§7.1）。
  ///
  /// 四个按钮的语义**必须分开写清**：它们在「服务端没开」「未授权」时的
  /// 行为完全不同，混成一个按钮只会给用户一个无法解释的失败。
  List<Widget> _manualSection(ThemeData theme, SyncState sync) {
    final blocking = sync.busy;
    return [
      Text(
        '「拉取最近记录」不依赖本机服务端，实时同步关着也能用；'
        '「请求安卓推送全量」需要本机服务端在听且设备已授权。',
        style: theme.textTheme.bodySmall,
      ),
      SettingsActions(
        children: [
          OutlinedButton.icon(
            key: const ValueKey('realtime-manual-pull'),
            onPressed: blocking ? null : sync.manualPullRecentRecords,
            icon: const Icon(Icons.download_outlined),
            label: const Text('拉取最近记录'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('realtime-manual-request-push'),
            onPressed: blocking ? null : sync.requestAndroidPushFull,
            icon: const Icon(Icons.sync_outlined),
            label: const Text('请求安卓推送全量'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('realtime-manual-push-history'),
            onPressed: blocking ? null : _pushToActivePeer,
            icon: const Icon(Icons.upload_outlined),
            label: const Text('推送历史'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('realtime-manual-push-keep'),
            onPressed: blocking ? null : _pushKeepToActivePeer,
            icon: const Icon(Icons.bookmark_outline),
            label: const Text('推送收藏'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('realtime-manual-push-settings'),
            onPressed: null,
            icon: const Icon(Icons.tune_outlined),
            label: const Text('推送设置（当前不可用）'),
          ),
        ],
      ),
      if (sync.lastPullResult != null)
        SelectableText(
          key: const ValueKey('realtime-manual-result'),
          '上次手动拉取：${_pullSummary(sync.lastPullResult!)}',
          style: theme.textTheme.bodySmall,
        ),
    ];
  }

  /// 引擎状态的用户可读描述。
  String _realtimeStateText(RealtimeEngineSnapshot snapshot) {
    if (!snapshot.running) return '未启用';
    final parts = <String>[
      if (snapshot.pollScheduled)
        '轮询中'
      else if (snapshot.pollPaused)
        '轮询已暂停'
      else
        '轮询未启动',
      if (snapshot.heartbeatScheduled) '心跳中',
      if (snapshot.pollFailures > 0) '失败 ${snapshot.pollFailures} 次',
      '游标 ${snapshot.cursor}',
    ];
    return parts.join(' · ');
  }

  /// 一次拉取结果的一行摘要。
  String _pullSummary(RealtimePollResult result) =>
      '${result.stats.describe()} '
      '（${result.siteCount} 个站点${result.cursorAdvanced ? '' : '，游标未推进'}）';

  /// 推送到「当前目标设备」对应的已授权对端。
  Future<void> _pushToActivePeer() async {
    final peer = _activePeer();
    if (peer == null) return;
    await _push(peer);
  }

  Future<void> _pushKeepToActivePeer() async {
    final peer = _activePeer();
    if (peer == null) return;
    await _pushKeep(peer);
  }

  /// 手动推送的目标：最近接入的设备（未授权时提示授权）。
  SyncPeer? _activePeer() {
    final base = _sync.realtimeDeviceBase;
    if (base != null) {
      for (final peer in _sync.peers) {
        if (normalizeBase(peer.address) == normalizeBase(base)) return peer;
      }
    }
    // 没有目标设备 / 目标未授权：给出可行动的原因，而不是静默什么都不做。
    _sync.clearMessages();
    return null;
  }

  Widget _deviceCard(ThemeData theme, AndroidDevice device) {
    final conversion = _sync.conversionFor(device.reachableBase);
    return SettingsGlassCard(
      key: ValueKey('android-device-${device.uuid}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${device.name}（${device.typeLabel}）',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: AppSpace.sm),
            SettingsActions(
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('android-import'),
                  onPressed: _sync.busy ? null : () => _import(device),
                  icon: const Icon(Icons.cloud_download_outlined),
                  label: const Text('导入站点'),
                ),
                OutlinedButton.icon(
                  key: ValueKey('android-lan-pair-${device.uuid}'),
                  onPressed: _sync.busy
                      ? null
                      : () async {
                          final ok = await _pairSecurePeer(
                            name: device.name,
                            uuid: device.uuid,
                            address: device.reachableBase,
                          );
                          if (ok && mounted) {
                            showToast(
                              '已为本次运行完成安全配对；不会发送同步数据',
                              kind: ToastKind.success,
                            );
                          }
                        },
                  icon: const Icon(Icons.verified_user_outlined),
                  label: Text(
                    _sync.isLanPeerPaired(
                          deviceBase: device.reachableBase,
                          targetUuid: device.uuid,
                        )
                        ? '重新安全配对'
                        : '安全发送配对',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            SelectableText(
              '可达地址 ${device.reachableBase} · '
              '设备自报 ${device.reportedIp.isEmpty ? '(未提供)' : device.reportedIp} · '
              '标识 ${device.maskedUuid}'
              '${conversion == null ? '' : ' · 站点 ${conversion.siteCount}'}',
              style: theme.textTheme.bodySmall,
            ),
            if (conversion != null && conversion.hostRewrites.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('站点地址已修正', style: theme.textTheme.labelLarge),
              for (final rewrite in conversion.hostRewrites.take(5))
                SelectableText(
                  '${rewrite.from} → ${rewrite.to}',
                  key: ValueKey('bridge-host-${rewrite.siteKey}'),
                  style: theme.textTheme.bodySmall,
                ),
            ],
            if (conversion != null && conversion.diagnostics.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final line in conversion.diagnostics)
                Text(line, style: theme.textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }

  Widget _peerTile(ThemeData theme, SyncPeer peer) => ListTile(
    key: ValueKey('sync-peer-${peer.uuid}'),
    leading: const Icon(Icons.devices_other_outlined),
    title: Text(peer.name),
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${peer.maskedUuid} · ${peer.address}'),
        const SizedBox(height: AppSpace.sm),
        SettingsActions(
          children: [
            FilledButton.tonal(
              key: const ValueKey('android-sync-push-now'),
              onPressed: _sync.busy ? null : () => _push(peer),
              child: const Text('推送到设备'),
            ),
            FilledButton.tonal(
              key: ValueKey('android-sync-push-keep-${peer.uuid}'),
              onPressed: _sync.busy ? null : () => _pushKeep(peer),
              child: const Text('推送收藏'),
            ),
            OutlinedButton(
              key: ValueKey('android-sync-pair-${peer.uuid}'),
              onPressed: _sync.busy
                  ? null
                  : () => _pairSecurePeer(
                      name: peer.name,
                      uuid: peer.uuid,
                      address: peer.address,
                    ),
              child: Text(
                _sync.isLanPeerPaired(
                      deviceBase: peer.address,
                      targetUuid: peer.uuid,
                    )
                    ? '已安全配对 · 重新配对'
                    : '安全配对',
              ),
            ),
            IconButton(
              key: ValueKey('sync-peer-revoke-${peer.uuid}'),
              tooltip: '移除授权',
              onPressed: () => _sync.revokePeer(peer.uuid),
              icon: const Icon(Icons.link_off_outlined),
            ),
          ],
        ),
      ],
    ),
  );
}

/// 配置行第二行摘要：站点/直播/更新时间 + 后台检查结果。
///
/// 启动后台刷新是静默的，用户能看到的痕迹只有这一行：检查成功显示「几分钟前
/// 检查过」，失败显示原因。不弹窗、不弹横幅，但也不瞒着。
bool _isWebDavPlaceholder(ConfigRecord record) =>
    record.contentType == webDavSubscriptionContentType && record.json.isEmpty;

String _configRowMetadata(ConfigRecord record, {required int nowMs}) {
  if (_isWebDavPlaceholder(record)) return '仅同步地址，点击加载';
  final parts = <String>[
    '站点 ${record.siteCount}',
    '直播 ${record.liveCount}',
    if (record.backupUrls.isNotEmpty) '备用 ${record.backupUrls.length}',
    '更新 ${record.updatedAt.toLocal()}',
  ];
  final error = record.lastCheckError?.trim() ?? '';
  final checkedAt = record.lastCheckedAt;
  if (error.isNotEmpty) {
    parts.add('检查失败：$error');
  } else if (checkedAt != null) {
    final ago = watchedAgoLabel(checkedAt.millisecondsSinceEpoch, nowMs: nowMs);
    parts.add(ago.isEmpty ? '已检查' : '$ago检查过');
  }
  return parts.join(' · ');
}

/// 导入页的「自动安装站源」进度行（用户实测 2026-11-24：后台在装，界面只报
/// 「缺少桌面 JVM 站源」）。
///
/// 只读：数据全部来自 [AppState.cspProvisionProgress] / [AppState.cspProvisionSummary]。
class CspProvisionProgressLine extends StatelessWidget {
  const CspProvisionProgressLine({
    super.key,
    required this.progress,
    this.summary,
  });

  final CspProvisionProgress progress;

  /// 结束后保留一次的摘要；[progress.active] 为真时不显示。
  final String? summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (progress.active) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(
            key: const ValueKey('csp-provision-progress-bar'),
            value: progress.done == 0 ? null : progress.fraction,
            semanticsLabel: progress.label,
            semanticsValue: progress.done == 0 || progress.total == 0
                ? '正在准备站源'
                : '${(progress.fraction! * 100).round()}',
            minHeight: 3,
          ),
          const SizedBox(height: 6),
          Text(
            progress.label,
            key: const ValueKey('csp-provision-progress-label'),
            style: theme.textTheme.bodySmall,
          ),
        ],
      );
    }
    final text = summary ?? '';
    if (text.isEmpty) return const SizedBox.shrink();
    return Text(
      text,
      key: const ValueKey('csp-provision-summary'),
      style: theme.textTheme.bodySmall,
    );
  }
}
