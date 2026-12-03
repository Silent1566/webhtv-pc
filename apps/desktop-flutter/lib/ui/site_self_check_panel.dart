import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/protocol.dart';
import '../services/site_self_check.dart';
import '../services/site_self_check_store.dart';
import '../services/site_service.dart';
import '../services/direct_spider_registrar.dart' show directSpiderKind;
import '../services/spider_registry.dart'
    show SpiderLocalBinding, CspJvmBinding;
import 'health_filter_controls.dart';
import 'settings_layout.dart';
import 'tokens.dart';

/// An additive, manual-only diagnostic surface. No browsing state is changed.
class SiteSelfCheckPanel extends StatefulWidget {
  const SiteSelfCheckPanel({
    super.key,
    required this.service,
    required this.sites,
    this.showTitle = true,
    this.store,
    this.scopeKey = 'default',
    this.blockedSiteKeys = const {},
    this.onSetBlocked,
  });
  final SiteService? service;
  final List<Site> sites;
  final SiteCheckStore? store;
  final String scopeKey;
  final Set<String> blockedSiteKeys;
  final Future<bool> Function(String key, bool blocked)? onSetBlocked;

  /// Omit the section title when the route already provides it.
  final bool showTitle;

  @override
  State<SiteSelfCheckPanel> createState() => _SiteSelfCheckPanelState();
}

enum _ManualStageFilter {
  any,
  success,
  failed,
  empty,
  timedOut,
  cancelled,
  running,
  notChecked,
  skipped,
}

const Map<_ManualStageFilter, String> _manualStageFilterLabels = {
  _ManualStageFilter.any: '全部状态',
  _ManualStageFilter.success: '成功',
  _ManualStageFilter.failed: '失败',
  _ManualStageFilter.empty: '空内容',
  _ManualStageFilter.timedOut: '超时',
  _ManualStageFilter.cancelled: '取消',
  _ManualStageFilter.running: '进行中',
  _ManualStageFilter.notChecked: '未检查',
  _ManualStageFilter.skipped: '跳过',
};

_ManualStageFilter _manualStageFilterFrom(String label) =>
    _manualStageFilterLabels.entries
        .firstWhere((entry) => entry.value == label)
        .key;

const String _allCheckStatuses = '全部结论';

class _SiteSelfCheckPanelState extends State<SiteSelfCheckPanel> {
  SiteSelfCheck? _check;
  final Set<String> _selected = {};
  final TextEditingController _filterName = TextEditingController();
  SiteCheckStatus? _statusFilter;
  final Map<SiteCheckPhase, _ManualStageFilter> _phaseFilters = {
    for (final phase in SiteCheckPhase.values) phase: _ManualStageFilter.any,
  };
  String? _error;
  String? _storageError;
  SiteCheckOptions _options = const SiteCheckOptions.defaults();
  final _keyword = TextEditingController(text: '爱');
  final _timeout = TextEditingController(text: '10');
  final _slow = TextEditingController(text: '8000');
  final Set<String> _resultSelected = {};
  final Set<String> _restoreSelected = {};
  Set<String> _blocked = {};
  Future<void> _ioTail = Future<void>.value();
  int _epoch = 0;
  int _loadId = 0;
  int _optionsRevision = 0;
  int _reportsRevision = 0;
  int _batchId = 0;
  int _writeRevision = 0;
  bool _loading = false;
  bool _writeFailed = false;
  bool _retryingPersistence = false;
  bool _changingBlocked = false;
  bool _persistBatch = false;
  bool _sortByStatus = true;
  List<SiteCheckReport> _lastSaved = const [];
  List<Site> get _sites {
    final configured =
        widget.service?.appConfig.sites.map((s) => s.key).toSet() ?? <String>{};
    final unique = <String, Site>{};
    for (final site in widget.sites) {
      if (!site.hide && configured.contains(site.key)) unique[site.key] = site;
    }
    return unique.values.toList();
  }

  @override
  void initState() {
    super.initState();
    _attach();
  }

  void _attach() {
    _blocked = {...widget.blockedSiteKeys};
    final service = widget.service;
    if (service != null) {
      _check = SiteSelfCheck(service: service)..addListener(_changed);
    }
    unawaited(_load());
  }

  void _detach() {
    _epoch++;
    _loadId++;
    _batchId++;
    _persistBatch = false;
    _check?.removeListener(_changed);
    _check?.dispose();
    _check = null;
  }

  @override
  void didUpdateWidget(covariant SiteSelfCheckPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service) ||
        oldWidget.scopeKey != widget.scopeKey ||
        !identical(oldWidget.store, widget.store)) {
      _detach();
      _selected.clear();
      _resultSelected.clear();
      _restoreSelected.clear();
      _lastSaved = const [];
      _changingBlocked = false;
      _resetResultFilters(notify: false);
      _error = null;
      _storageError = null;
      _writeFailed = false;
      _retryingPersistence = false;
      _attach();
    } else {
      _selected.retainAll(_sites.map((s) => s.key));
      if (!setEquals(oldWidget.blockedSiteKeys, widget.blockedSiteKeys)) {
        _blocked = {...widget.blockedSiteKeys};
      }
    }
  }

  Future<void> _load() async {
    final store = widget.store;
    if (store == null || _writeFailed || _retryingPersistence) return;
    final epoch = _epoch;
    final id = ++_loadId;
    final optionRevision = _optionsRevision;
    final reportRevision = _reportsRevision;
    final writeRevision = _writeRevision;
    final check = _check;
    final scope = widget.scopeKey;
    final sites = _sites;
    bool current() =>
        mounted &&
        epoch == _epoch &&
        id == _loadId &&
        identical(check, _check) &&
        identical(store, widget.store) &&
        !_writeFailed &&
        !_retryingPersistence &&
        writeRevision == _writeRevision &&
        optionRevision == _optionsRevision &&
        reportRevision == _reportsRevision &&
        check?.running != true;
    _loading = true;
    if (mounted) setState(() {});
    try {
      await _ioTail;
      if (!current()) return;
      final stored = await store.load(scopeKey: scope, currentSites: sites);
      if (!current()) return;
      if (optionRevision == _optionsRevision &&
          reportRevision == _reportsRevision &&
          check?.running != true) {
        _options = stored.options.normalized();
        _keyword.text = _options.searchKeyword.characters.take(80).toString();
        _options = _options.copyWith(searchKeyword: _keyword.text);
        _timeout.text = '${_options.stepTimeout.inSeconds}';
        _slow.text = '${_options.slowThresholdMs}';
      }
      if (reportRevision == _reportsRevision && check?.running != true) {
        check?.restoreReports(stored.reports);
      }
      _storageError = null;
    } catch (_) {
      if (current()) {
        _storageError = '读取本地体检数据失败，可重试读取；仍可使用当前内存设置运行。';
      }
    } finally {
      if (mounted && epoch == _epoch && id == _loadId) {
        setState(() => _loading = false);
      }
    }
  }

  Future<bool> _queueWrite(Future<void> Function() write, int epoch) {
    _writeRevision++;
    final result = _ioTail.then((_) async {
      try {
        await write();
        return true;
      } catch (_) {
        if (mounted && epoch == _epoch) {
          setState(() {
            _writeFailed = true;
            _lastSaved = const [];
            _storageError = '保存本地体检数据失败，内存结果仍保留；请检查存储权限后重试保存。';
          });
        }
        return false;
      }
    });
    _ioTail = result.then<void>((_) {});
    return result;
  }

  void _saveReports() {
    final store = widget.store;
    final reports = _check?.reports.where((r) => r.isTerminal).toList() ?? [];
    if (store == null || reports.isEmpty || listEquals(reports, _lastSaved)) {
      return;
    }
    _lastSaved = reports;
    final scope = widget.scopeKey;
    _queueWrite(
      () => store.saveReport(scopeKey: scope, reports: reports),
      _epoch,
    );
  }

  Future<void> _retryPersistence() async {
    final store = widget.store;
    if (store == null || _retryingPersistence) return;
    final epoch = _epoch;
    final scope = widget.scopeKey;
    final options = _options;
    final reports = _check?.reports.where((r) => r.isTerminal).toList() ?? [];
    setState(() => _retryingPersistence = true);
    final saved = _queueWrite(() async {
      await store.saveOptions(options);
      if (reports.isEmpty) {
        await store.clearReport(scopeKey: scope);
      } else {
        await store.saveReport(scopeKey: scope, reports: reports);
      }
    }, epoch);
    final writeRevision = _writeRevision;
    final ok = await saved;
    if (!mounted || epoch != _epoch) return;
    setState(() {
      _retryingPersistence = false;
      if (ok && writeRevision == _writeRevision) {
        _writeFailed = false;
        _storageError = null;
      }
    });
  }

  void _editOptions(SiteCheckOptions options) {
    _optionsRevision++;
    setState(() => _options = options.normalized());
    final store = widget.store;
    final saved = _options;
    if (store != null) _queueWrite(() => store.saveOptions(saved), _epoch);
  }

  void _changed() {
    if (_persistBatch) _saveReports();
    if (mounted) setState(() {});
  }

  List<Site> get _scopeSites {
    final sites = _sites;
    return switch (_options.scope) {
      SiteCheckScope.all => sites,
      SiteCheckScope.selected =>
        sites.where((s) => _selected.contains(s.key)).toList(),
      SiteCheckScope.available => sites.where((s) {
        final router = widget.service!.router;
        final available =
            router.preparedAvailability(s) ?? router.classifySite(s);
        return available.available && !available.preparing;
      }).toList(),
      SiteCheckScope.local =>
        sites
            .where(
              (s) =>
                  s.type == 3 &&
                  (SpiderLocalBinding.matches(s.api) ||
                      CspJvmBinding.matches(s.api) ||
                      directSpiderKind(s) != null ||
                      widget.service!.router.directSpiders.containsKey(s.key)),
            )
            .toList(),
    };
  }

  Future<void> _run(Iterable<Site> sites) async {
    final selected = sites.toList();
    final check = _check;
    if (check == null || check.running || selected.isEmpty) return;
    final epoch = _epoch;
    final batch = ++_batchId;
    _reportsRevision++;
    _persistBatch = true;
    setState(() => _error = null);
    try {
      await check.run(selected, options: _options);
      if (mounted && epoch == _epoch && batch == _batchId) _saveReports();
    } catch (_) {
      if (mounted && epoch == _epoch && batch == _batchId) {
        setState(() => _error = '无法开始体检，请重新选择当前配置中的站点（最多 100 个）。');
      }
    }
  }

  Future<bool> _confirm(String title, String detail) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(detail)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('self-check-confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _clear() async {
    final epoch = _epoch;
    if (!await _confirm(
      '清除最近报告？',
      '清除当前配置的内存和本地体检报告，不清除健康历史或设置。正在体检时会先取消，迟到结果不会恢复报告。',
    )) {
      return;
    }
    if (!mounted || epoch != _epoch) return;
    _batchId++;
    _loadId++;
    _reportsRevision++;
    _loading = false;
    _persistBatch = false;
    _lastSaved = const [];
    _resultSelected.clear();
    _check?.clearReports();
    final store = widget.store;
    final scope = widget.scopeKey;
    if (store != null) {
      _queueWrite(() => store.clearReport(scopeKey: scope), epoch);
    }
    setState(() {});
  }

  bool _canBlock(SiteCheckReport report) =>
      report.status == SiteCheckStatus.failed &&
      report.goodSteps == 0 &&
      report.scoredSteps > 0 &&
      report.stages.any(
        (s) =>
            s.phase != SiteCheckPhase.runtime &&
            s.phase != SiteCheckPhase.play &&
            s.status == SiteCheckStageStatus.failed,
      ) &&
      !report.stages.any(
        (s) =>
            s.status == SiteCheckStageStatus.timedOut ||
            s.status == SiteCheckStageStatus.cancelled,
      );

  Future<void> _changeBlocked(
    List<Site> sites,
    bool blocked, {
    bool confirm = true,
  }) async {
    final callback = widget.onSetBlocked;
    if (callback == null || sites.isEmpty || _changingBlocked) return;
    final epoch = _epoch;
    if (confirm &&
        !await _confirm(
          blocked ? '屏蔽所选失效站点？' : '恢复所选已屏蔽站点？',
          '${sites.map((s) => redactLogText(s.name)).join('、')}\n仅修改本地可逆屏蔽，不删除配置、源文件或 Spider，也不影响当前播放。',
        )) {
      return;
    }
    if (!mounted || epoch != _epoch) return;
    setState(() {
      _changingBlocked = true;
      _error = null;
    });
    var failed = false;
    for (final site in sites) {
      if (!mounted || epoch != _epoch) return;
      try {
        final ok = await callback(site.key, blocked);
        if (!mounted || epoch != _epoch) return;
        if (ok) {
          setState(() {
            blocked ? _blocked.add(site.key) : _blocked.remove(site.key);
            _resultSelected.remove(site.key);
            _restoreSelected.remove(site.key);
          });
        } else {
          failed = true;
        }
      } catch (_) {
        failed = true;
      }
    }
    if (mounted && epoch == _epoch) {
      setState(() {
        _changingBlocked = false;
        if (failed) _error = '操作未保存，屏蔽状态没有改变；请重试。';
      });
    }
  }

  Widget _optionsControls(bool running) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final mode in SiteCheckMode.values)
              ChoiceChip(
                key: ValueKey('self-check-mode-${mode.name}'),
                label: Text(mode == SiteCheckMode.quick ? '快速体检' : '全量体检'),
                selected: _options.mode == mode,
                onSelected: running
                    ? null
                    : (_) => _editOptions(_options.copyWith(mode: mode)),
              ),
            _optionMenu(
              'scope',
              '范围',
              _scopeLabel(_options.scope),
              SiteCheckScope.values.map(_scopeLabel).toList(),
              (value) => _editOptions(
                _options.copyWith(
                  scope: SiteCheckScope.values.firstWhere(
                    (scope) => _scopeLabel(scope) == value,
                  ),
                ),
              ),
              running,
            ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          switch (_options.scope) {
            SiteCheckScope.all => '全部范围仅列出站点；仍需勾选并点击开始，不会自动运行。',
            SiteCheckScope.selected => '只显示已勾选站点；选择被完整保留，可切回全部继续修改。',
            SiteCheckScope.available => '仅列出已注册或就绪的运行时，不代表联网可用；仍只检查勾选站点。',
            SiteCheckScope.local =>
              '仅列出本地 Spider、JVM 及直连 JS/Python 源；不是所有 URL 都是本地源。',
          },
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        ExpansionTile(
          key: const ValueKey('self-check-options'),
          tilePadding: EdgeInsets.zero,
          title: const Text('体检设置'),
          subtitle: Text(
            '并发 ${_options.concurrency} · 每步 ${_options.stepTimeout.inSeconds} 秒 · 慢速标记 ≥ ${_options.slowThresholdMs} ms',
          ),
          childrenPadding: const EdgeInsets.only(
            top: AppSpace.md,
            bottom: AppSpace.md,
          ),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: AppSpace.md,
                runSpacing: AppSpace.md,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _optionMenu(
                    'concurrency',
                    '并发',
                    '${_options.concurrency} 站',
                    const ['1 站', '2 站'],
                    (value) => _editOptions(
                      _options.copyWith(
                        concurrency: int.parse(value.substring(0, 1)),
                      ),
                    ),
                    running,
                  ),
                  SizedBox(
                    width: 160,
                    child: TextField(
                      key: const ValueKey('self-check-timeout'),
                      controller: _timeout,
                      enabled: !running,
                      decoration: const InputDecoration(
                        labelText: '每步超时（秒）',
                        helperText: '3–30 秒，总预算不变',
                      ),
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(2),
                      ],
                      onChanged: (value) {
                        final n = int.tryParse(value);
                        if (n != null) {
                          _editOptions(
                            _options.copyWith(
                              stepTimeout: Duration(seconds: n),
                            ),
                          );
                        }
                      },
                      onSubmitted: (_) => setState(
                        () =>
                            _timeout.text = '${_options.stepTimeout.inSeconds}',
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 180,
                    child: TextField(
                      key: const ValueKey('self-check-slow'),
                      controller: _slow,
                      enabled: !running,
                      decoration: const InputDecoration(
                        labelText: '慢速阈值（ms）',
                        helperText: '仅标记，不中止、不扣分',
                      ),
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(8),
                      ],
                      onChanged: (value) {
                        final n = int.tryParse(value);
                        if (n != null) {
                          _editOptions(_options.copyWith(slowThresholdMs: n));
                        }
                      },
                      onSubmitted: (_) => setState(
                        () => _slow.text = '${_options.slowThresholdMs}',
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 260,
                    child: TextField(
                      key: const ValueKey('self-check-keyword'),
                      controller: _keyword,
                      enabled: !running,
                      maxLength: 80,
                      decoration: const InputDecoration(
                        labelText: '搜索关键词',
                        helperText: '仅全量模式使用，最多 80 字符',
                      ),
                      onChanged: (value) =>
                          _editOptions(_options.copyWith(searchKeyword: value)),
                    ),
                  ),
                ],
              ),
            ),
            SwitchListTile.adaptive(
              key: const ValueKey('self-check-play'),
              contentPadding: EdgeInsets.zero,
              title: const Text('检查首集地址（不实播）'),
              subtitle: const Text(
                '默认关闭。不启动播放器、解析器或嗅探，不下载媒体；第三方 Spider.play 仍可能产生联网或会话副作用，无法安全独占时跳过。',
              ),
              value: _options.playCheck,
              onChanged: running || _options.mode != SiteCheckMode.full
                  ? null
                  : (value) =>
                        _editOptions(_options.copyWith(playCheck: value)),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                widget.store == null
                    ? '未接入本地存储：设置仅在当前页面有效。'
                    : '设置保存在本机；最近报告按当前配置隔离，不保存原始错误或播放目标。',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _optionMenu(
    String key,
    String label,
    String value,
    List<String> options,
    ValueChanged<String> onChanged,
    bool disabled,
  ) => ExcludeFocus(
    excluding: disabled,
    child: IgnorePointer(
      ignoring: disabled,
      child: Opacity(
        opacity: disabled ? .55 : 1,
        child: healthFilterSelect(
          context: context,
          key: ValueKey('self-check-$key'),
          label: label,
          value: value,
          options: options,
          onChanged: onChanged,
        ),
      ),
    ),
  );

  Widget _blockedSection(List<Site> sites, bool running) {
    final blocked = sites.where((s) => _blocked.contains(s.key)).toList();
    return Column(
      key: const ValueKey('self-check-blocked'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: AppSpace.lg),
        Text(
          '已屏蔽（${blocked.length}）',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: AppSpace.xs),
        const Text('仅本地可逆屏蔽，不删除配置或 Spider，不影响当前播放；已屏蔽站仍可勾选体检。'),
        if (blocked.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpace.sm),
            child: Text('没有已屏蔽站点。'),
          ),
        for (final site in blocked)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.sm),
            child: Row(
              children: [
                Checkbox(
                  key: ValueKey('self-check-blocked-select-${site.key}'),
                  value: _restoreSelected.contains(site.key),
                  onChanged:
                      widget.onSetBlocked == null || running || _changingBlocked
                      ? null
                      : (value) => setState(() {
                          value == true
                              ? _restoreSelected.add(site.key)
                              : _restoreSelected.remove(site.key);
                        }),
                ),
                Expanded(child: Text(redactLogText(site.name))),
                TextButton(
                  key: ValueKey('self-check-restore-${site.key}'),
                  onPressed:
                      widget.onSetBlocked == null || running || _changingBlocked
                      ? null
                      : () => unawaited(
                          _changeBlocked([site], false, confirm: false),
                        ),
                  child: const Text('恢复'),
                ),
              ],
            ),
          ),
        if (blocked.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const ValueKey('self-check-restore-selected'),
              onPressed:
                  widget.onSetBlocked == null ||
                      running ||
                      _changingBlocked ||
                      !blocked.any((s) => _restoreSelected.contains(s.key))
                  ? null
                  : () => unawaited(
                      _changeBlocked(
                        blocked
                            .where((s) => _restoreSelected.contains(s.key))
                            .toList(),
                        false,
                      ),
                    ),
              child: const Text('恢复所选已屏蔽站点'),
            ),
          ),
      ],
    );
  }

  @override
  void dispose() {
    _filterName.dispose();
    _keyword.dispose();
    _timeout.dispose();
    _slow.dispose();
    _detach();
    super.dispose();
  }

  bool get _hasResultFilters =>
      _filterName.text.trim().isNotEmpty ||
      _statusFilter != null ||
      _phaseFilters.values.any((filter) => filter != _ManualStageFilter.any);

  bool _phaseMatches(
    SiteCheckReport report,
    SiteCheckPhase phase,
    _ManualStageFilter filter,
  ) {
    final stages = report.stages.where((s) => s.phase == phase);
    return switch (filter) {
      _ManualStageFilter.any => true,
      _ManualStageFilter.notChecked => stages.isEmpty,
      _ManualStageFilter.success => stages.any(
        (s) => s.status == SiteCheckStageStatus.success,
      ),
      _ManualStageFilter.failed => stages.any(
        (s) => s.status == SiteCheckStageStatus.failed,
      ),
      _ManualStageFilter.empty => stages.any(
        (s) => s.status == SiteCheckStageStatus.empty,
      ),
      _ManualStageFilter.timedOut => stages.any(
        (s) => s.status == SiteCheckStageStatus.timedOut,
      ),
      _ManualStageFilter.cancelled => stages.any(
        (s) => s.status == SiteCheckStageStatus.cancelled,
      ),
      _ManualStageFilter.skipped => stages.any(
        (s) => s.status == SiteCheckStageStatus.skipped,
      ),
      _ManualStageFilter.running => stages.any(
        (s) => s.status == SiteCheckStageStatus.running,
      ),
    };
  }

  List<SiteCheckReport> _visibleReports(List<SiteCheckReport> reports) {
    final query = _filterName.text.trim().toLowerCase();
    final visible = reports.where((report) {
      final nameMatches =
          query.isEmpty ||
          report.site.name.toLowerCase().contains(query) ||
          report.site.key.toLowerCase().contains(query);
      return nameMatches &&
          (_statusFilter == null || report.status == _statusFilter) &&
          _phaseFilters.entries.every(
            (entry) => _phaseMatches(report, entry.key, entry.value),
          );
    }).toList();
    visible.sort((a, b) {
      if (_sortByStatus) {
        final compared = a.status.index.compareTo(b.status.index);
        if (compared != 0) return compared;
      }
      return a.site.name.compareTo(b.site.name);
    });
    return visible;
  }

  List<String> get _statusFilterOptions => [
    _allCheckStatuses,
    for (final status in SiteCheckStatus.values) _status(status),
  ];

  SiteCheckStatus? _statusFromFilter(String label) {
    if (label == _allCheckStatuses) return null;
    for (final status in SiteCheckStatus.values) {
      if (_status(status) == label) return status;
    }
    return null;
  }

  void _resetResultFilters({bool notify = true}) {
    _filterName.clear();
    _statusFilter = null;
    _phaseFilters.updateAll((_, _) => _ManualStageFilter.any);
    if (notify && mounted) setState(() {});
  }

  Widget _buildSection({required List<Widget> children}) {
    final description = _options.mode == SiteCheckMode.quick
        ? '快速模式只检查首页和分类，不检查详情、搜索或播放；结果不代表已验证能播。'
        : '全量模式增加详情与独立搜索；可选首集地址检查不实播，结果不代表已验证能播。';
    if (widget.showTitle) {
      return SettingsSection(
        title: '手动站点体检',
        description: description,
        children: children,
      );
    }
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            description,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpace.md),
          ...children,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sites = _sites;
    final scopeSites = _scopeSites;
    final chosen = scopeSites.where((s) => _selected.contains(s.key)).toList();
    final check = _check;
    final running = check?.running ?? false;
    final reports = check?.reports ?? const <SiteCheckReport>[];
    final visibleReports = _visibleReports(reports);
    final retry = reports
        .where(
          (r) =>
              r.isTerminal &&
              r.status != SiteCheckStatus.success &&
              chosen.any((s) => s.key == r.site.key),
        )
        .map((r) => r.site)
        .toList();
    return _buildSection(
      children: [
        Text(
          '开始后会联网，并可能运行当前配置提供的用户 Spider。仅在你点击开始后执行，不改变当前浏览或播放站点。',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: AppSpace.sm),
        Text(
          '每批最多 100 站 · 并发 ${_options.concurrency} 站 · 每站总预算 30 秒 · 最多检查 2 个内容分类',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpace.md),
        _optionsControls(running),
        const SizedBox(height: AppSpace.sm),
        if (widget.service == null)
          const Text('请先导入并启用配置，再选择要体检的站点。')
        else if (sites.isEmpty)
          const Text('当前配置没有可选择的站点，请检查配置内容或站点显示设置。')
        else ...[
          Wrap(
            spacing: AppSpace.md,
            runSpacing: AppSpace.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '已选 ${_selected.length} / ${sites.length} 站 · 当前范围勾选 ${chosen.length} 站',
              ),
              TextButton(
                key: const ValueKey('self-check-select-all'),
                onPressed: running
                    ? null
                    : () => setState(() {
                        for (final site in scopeSites) {
                          if (_selected.length >= SiteSelfCheck.maxSites) break;
                          _selected.add(site.key);
                        }
                      }),
                child: Text(
                  sites.length > SiteSelfCheck.maxSites ? '选择前 100 站' : '全选',
                ),
              ),
              TextButton(
                onPressed: running || _selected.isEmpty
                    ? null
                    : () => setState(_selected.clear),
                child: const Text('清空选择'),
              ),
            ],
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 216),
            child: Scrollbar(
              child: ListView(
                shrinkWrap: true,
                primary: false,
                children: [
                  for (final site in scopeSites)
                    CheckboxListTile(
                      key: ValueKey('self-check-site-${site.key}'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(redactLogText(site.name)),
                      subtitle: _blocked.contains(site.key)
                          ? const Text('已屏蔽 · 仍可手动检查')
                          : null,
                      value: _selected.contains(site.key),
                      onChanged:
                          running ||
                              (!_selected.contains(site.key) &&
                                  _selected.length >= SiteSelfCheck.maxSites)
                          ? null
                          : (value) => setState(() {
                              if (value == true) {
                                _selected.add(site.key);
                              } else {
                                _selected.remove(site.key);
                              }
                            }),
                    ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: AppSpace.md),
        SettingsActions(
          children: [
            FilledButton.icon(
              key: const ValueKey('self-check-start'),
              onPressed: check == null || running || chosen.isEmpty
                  ? null
                  : () => unawaited(_run(chosen)),
              icon: const Icon(Icons.fact_check_outlined),
              label: Text(reports.isEmpty ? '开始体检' : '重跑所选站点'),
            ),
            if (running)
              OutlinedButton.icon(
                key: const ValueKey('self-check-cancel'),
                onPressed: check?.cancel,
                icon: const Icon(Icons.stop_circle_outlined),
                label: const Text('取消体检'),
              ),
            if (!running && retry.isNotEmpty)
              OutlinedButton(
                key: const ValueKey('self-check-retry'),
                onPressed: () => unawaited(_run(retry)),
                child: const Text('重试未通过站点'),
              ),
          ],
        ),
        if (widget.store != null)
          SettingsActions(
            children: [
              TextButton.icon(
                key: const ValueKey('self-check-reload'),
                onPressed: running || _writeFailed || _retryingPersistence
                    ? null
                    : () => unawaited(_load()),
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(_loading ? '正在读取本地数据…' : '重新读取最近报告'),
              ),
              TextButton(
                key: const ValueKey('self-check-clear'),
                onPressed: reports.isEmpty ? null : () => unawaited(_clear()),
                child: const Text('清除最近报告'),
              ),
            ],
          ),
        if (_writeFailed)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('self-check-save-retry'),
              onPressed: running || _retryingPersistence
                  ? null
                  : _retryPersistence,
              icon: const Icon(Icons.save_outlined, size: 18),
              label: const Text('重试保存内存设置与报告'),
            ),
          ),
        if (_storageError != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.sm),
            child: Text(
              _storageError!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.sm),
            child: Text(
              _error!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        const SizedBox(height: AppSpace.md),
        Text(
          '取消会停止后续调度。运行时未提供请求级取消能力时，只能停止等待，后台任务可能继续；不会强停共享宿主。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (reports.isNotEmpty) ...[
          const SizedBox(height: AppSpace.lg),
          Semantics(
            liveRegion: true,
            child: Text(
              check!.total == 0
                  ? '最近报告 · ${reports.length} 站'
                  : '${running ? '正在体检' : '本批次已结束'} · ${check.completed} / ${check.total} 站完成',
              style: theme.textTheme.titleSmall,
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          LinearProgressIndicator(
            value: check.total == 0 ? 1 : check.completed / check.total,
            semanticsLabel: '站点体检进度',
          ),
          const SizedBox(height: AppSpace.sm),
          Text(
            '本批次结果会计入站点健康页的历史调用统计，但两者口径不同：返回分类不等于返回内容，有限可用表示仅部分内容阶段有结果。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          if (widget.onSetBlocked != null)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                key: const ValueKey('self-check-block-selected'),
                onPressed:
                    running ||
                        _changingBlocked ||
                        !visibleReports.any(
                          (r) =>
                              _canBlock(r) &&
                              _resultSelected.contains(r.site.key) &&
                              !_blocked.contains(r.site.key),
                        )
                    ? null
                    : () => unawaited(
                        _changeBlocked(
                          visibleReports
                              .where(
                                (r) =>
                                    _canBlock(r) &&
                                    _resultSelected.contains(r.site.key) &&
                                    !_blocked.contains(r.site.key),
                              )
                              .map((r) => r.site)
                              .toList(),
                          true,
                        ),
                      ),
                child: const Text('屏蔽所选失效站点'),
              ),
            ),
          HealthFilterBar(
            summary: '显示 ${visibleReports.length} / ${reports.length} 站',
            children: [
              healthFilterNameField(
                key: const ValueKey('self-check-filter-name'),
                controller: _filterName,
                hint: '搜索站点名称或标识',
                onChanged: (_) => setState(() {}),
              ),
              healthFilterSelect(
                context: context,
                key: const ValueKey('self-check-filter-status'),
                label: '结论',
                value: _statusFilter == null
                    ? _allCheckStatuses
                    : _status(_statusFilter!),
                options: _statusFilterOptions,
                onChanged: (value) =>
                    setState(() => _statusFilter = _statusFromFilter(value)),
              ),
              for (final phase in SiteCheckPhase.values)
                healthFilterSelect(
                  context: context,
                  key: ValueKey('self-check-filter-${phase.name}'),
                  label: _phase(phase),
                  value: _manualStageFilterLabels[_phaseFilters[phase]]!,
                  options: _manualStageFilterLabels.values.toList(),
                  onChanged: (value) => setState(
                    () => _phaseFilters[phase] = _manualStageFilterFrom(value),
                  ),
                ),
              healthFilterSelect(
                context: context,
                key: const ValueKey('self-check-sort'),
                label: '排序',
                value: _sortByStatus ? '结论优先' : '名称',
                options: const ['结论优先', '名称'],
                onChanged: (value) =>
                    setState(() => _sortByStatus = value == '结论优先'),
              ),
              if (_hasResultFilters)
                TextButton.icon(
                  key: const ValueKey('self-check-filter-reset'),
                  onPressed: _resetResultFilters,
                  icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                  label: const Text('重置筛选'),
                ),
            ],
          ),
          Text(
            '筛选只改变最近报告的显示，不扩大检查范围。快速结果不包含详情、搜索或首集地址验证。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          if (visibleReports.isEmpty)
            const Text('没有匹配的体检结果。')
          else
            for (final report in visibleReports)
              _ReportRow(
                report: report,
                blocked: _blocked.contains(report.site.key),
                onRecheck: running
                    ? null
                    : () => unawaited(_run([report.site])),
                selectable:
                    widget.onSetBlocked != null &&
                    _canBlock(report) &&
                    !_blocked.contains(report.site.key),
                selected: _resultSelected.contains(report.site.key),
                onSelected: running || _changingBlocked
                    ? null
                    : (value) => setState(() {
                        value
                            ? _resultSelected.add(report.site.key)
                            : _resultSelected.remove(report.site.key);
                      }),
              ),
        ],
        _blockedSection(sites, running),
      ],
    );
  }
}

String _scopeLabel(SiteCheckScope scope) => switch (scope) {
  SiteCheckScope.all => '全部',
  SiteCheckScope.selected => '所选',
  SiteCheckScope.available => '运行时可用',
  SiteCheckScope.local => '本地 Spider',
};

String _checkedAt(DateTime? checkedAt) {
  if (checkedAt == null) return '时间未知';
  final time = checkedAt.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
}

String _status(SiteCheckStatus status) => switch (status) {
  SiteCheckStatus.queued => '排队中',
  SiteCheckStatus.running => '检查中',
  SiteCheckStatus.success => '内容检查通过',
  SiteCheckStatus.limited => '有限可用',
  SiteCheckStatus.empty => '无内容',
  SiteCheckStatus.failed => '失败',
  SiteCheckStatus.timedOut => '超时',
  SiteCheckStatus.cancelled => '已取消',
};
String _phase(SiteCheckPhase phase) => switch (phase) {
  SiteCheckPhase.runtime => '运行时',
  SiteCheckPhase.home => '首页',
  SiteCheckPhase.category => '分类',
  SiteCheckPhase.detail => '详情',
  SiteCheckPhase.search => '搜索',
  SiteCheckPhase.play => '首集地址',
};

typedef _StatusView = ({String label, IconData icon, Color color});

_StatusView _stageView(
  BuildContext context,
  SiteCheckPhase phase,
  List<SiteCheckStage> stages,
) {
  final colors = context.semanticColors;
  if (stages.isEmpty) {
    return (
      label: '未检查',
      icon: Icons.radio_button_unchecked,
      color: colors.statusUnknown,
    );
  }
  if (stages.any((s) => s.status == SiteCheckStageStatus.running)) {
    return (label: '进行中', icon: Icons.hourglass_top, color: colors.magnitude);
  }
  final successes = stages
      .where((s) => s.status == SiteCheckStageStatus.success)
      .length;
  final misses = stages
      .where(
        (s) =>
            s.status == SiteCheckStageStatus.failed ||
            s.status == SiteCheckStageStatus.empty ||
            s.status == SiteCheckStageStatus.timedOut,
      )
      .length;
  if (successes > 0 && misses > 0) {
    return (
      label: '部分通过',
      icon: Icons.warning_amber_rounded,
      color: colors.statusDegraded,
    );
  }
  if (stages.any((s) => s.status == SiteCheckStageStatus.timedOut)) {
    return (
      label: '超时',
      icon: Icons.timer_outlined,
      color: colors.statusDegraded,
    );
  }
  if (stages.any((s) => s.status == SiteCheckStageStatus.failed)) {
    return (label: '失败', icon: Icons.error_outline, color: colors.statusFailed);
  }
  if (stages.any((s) => s.status == SiteCheckStageStatus.empty)) {
    return (
      label: '无结果',
      icon: Icons.inbox_outlined,
      color: colors.statusDegraded,
    );
  }
  if (successes > 0) {
    return (
      label: phase == SiteCheckPhase.runtime
          ? '就绪'
          : phase == SiteCheckPhase.play
          ? '候选地址'
          : '通过',
      icon: Icons.check_circle_outline,
      color: colors.statusOk,
    );
  }
  if (stages.any((s) => s.status == SiteCheckStageStatus.cancelled)) {
    return (
      label: '已取消',
      icon: Icons.cancel_outlined,
      color: colors.statusUnknown,
    );
  }
  if (phase == SiteCheckPhase.play &&
      stages.any((s) => s.reason == '播放地址检查未启用')) {
    return (
      label: '未启用',
      icon: Icons.do_not_disturb_on_outlined,
      color: colors.statusUnknown,
    );
  }
  if (phase == SiteCheckPhase.play &&
      stages.any((s) => s.reason?.startsWith('待外部解析') == true)) {
    return (
      label: '待解析',
      icon: Icons.pending_outlined,
      color: colors.statusDegraded,
    );
  }
  return (
    label: '跳过',
    icon: Icons.skip_next_outlined,
    color: colors.statusUnknown,
  );
}

_StatusView _reportView(BuildContext context, SiteCheckReport report) {
  final colors = context.semanticColors;
  final incomplete = report.goodSteps < report.scoredSteps;
  final onlyEmpty =
      report.scoredSteps > 0 &&
      report.stages
          .where((s) => s.isScored)
          .every((s) => s.status == SiteCheckStageStatus.empty);
  if (report.status == SiteCheckStatus.success && incomplete) {
    return (
      label: '部分环节未通过',
      icon: Icons.warning_amber_rounded,
      color: colors.statusDegraded,
    );
  }
  if (report.status == SiteCheckStatus.failed && onlyEmpty) {
    return (
      label: '未取得内容',
      icon: Icons.inbox_outlined,
      color: colors.statusDegraded,
    );
  }
  return switch (report.status) {
    SiteCheckStatus.success => (
      label: _status(report.status),
      icon: Icons.check_circle_outline,
      color: colors.statusOk,
    ),
    SiteCheckStatus.failed => (
      label: _status(report.status),
      icon: Icons.error_outline,
      color: colors.statusFailed,
    ),
    SiteCheckStatus.limited || SiteCheckStatus.timedOut => (
      label: _status(report.status),
      icon: Icons.warning_amber_rounded,
      color: colors.statusDegraded,
    ),
    SiteCheckStatus.running => (
      label: _status(report.status),
      icon: Icons.hourglass_top,
      color: colors.magnitude,
    ),
    _ => (
      label: _status(report.status),
      icon: Icons.radio_button_unchecked,
      color: colors.statusUnknown,
    ),
  };
}

class _StatusLabel extends StatelessWidget {
  const _StatusLabel({required this.view, required this.label, super.key});
  final _StatusView view;
  final String label;
  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    child: ExcludeSemantics(
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.sm,
          vertical: AppSpace.xs,
        ),
        decoration: BoxDecoration(
          color: view.color.withValues(alpha: 0.10),
          borderRadius: AppRadius.smAll,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(view.icon, size: 18, color: view.color),
            const SizedBox(width: AppSpace.xs),
            Flexible(
              child: Text(
                label,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: view.color),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _ReportRow extends StatelessWidget {
  const _ReportRow({
    required this.report,
    required this.blocked,
    required this.selectable,
    required this.selected,
    this.onRecheck,
    this.onSelected,
  });
  final SiteCheckReport report;
  final bool blocked;
  final bool selectable;
  final bool selected;
  final VoidCallback? onRecheck;
  final ValueChanged<bool>? onSelected;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.semanticColors;
    final verdict = _reportView(context, report);
    final alerts = <String>[
      for (final phase in [
        SiteCheckPhase.home,
        SiteCheckPhase.category,
        SiteCheckPhase.detail,
        SiteCheckPhase.search,
      ])
        if (report.stages.any(
          (s) =>
              s.phase == phase &&
              (s.status == SiteCheckStageStatus.empty ||
                  s.status == SiteCheckStageStatus.failed ||
                  s.status == SiteCheckStageStatus.timedOut),
        ))
          '${_phase(phase)}${_stageView(context, phase, report.stages.where((s) => s.phase == phase).toList()).label}',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
      child: ExpansionTile(
        key: ValueKey('self-check-result-${report.site.key}'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(
          top: AppSpace.sm,
          bottom: AppSpace.md,
        ),
        title: Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              redactLogText(report.site.name),
              style: theme.textTheme.titleSmall,
            ),
            _StatusLabel(view: verdict, label: verdict.label),
            if (blocked)
              Text(
                '已屏蔽',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.statusUnknown,
                ),
              ),
          ],
        ),
        leading: selectable
            ? Checkbox(
                key: ValueKey('self-check-result-select-${report.site.key}'),
                value: selected,
                onChanged: onSelected == null
                    ? null
                    : (value) => onSelected!(value == true),
                semanticLabel: '选择屏蔽 ${redactLogText(report.site.name)}',
              )
            : null,
        trailing: Wrap(
          spacing: AppSpace.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IconButton(
              key: ValueKey('self-check-recheck-${report.site.key}'),
              tooltip: '复检这一站',
              icon: const Icon(Icons.refresh),
              onPressed: onRecheck,
            ),
            const Icon(Icons.expand_more, size: 20),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: AppSpace.sm),
            Text(
              '${report.mode == SiteCheckMode.quick ? '快速结果' : '全量结果'} · 步骤 ${report.goodSteps}/${report.scoredSteps} · ${report.elapsed.inMilliseconds} ms${report.isSlow ? ' · 慢速' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpace.sm),
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [
                for (final phase in SiteCheckPhase.values)
                  _StatusLabel(
                    key: ValueKey(
                      'self-check-stage-summary-${report.site.key}-${phase.name}',
                    ),
                    view: _stageView(
                      context,
                      phase,
                      report.stages.where((s) => s.phase == phase).toList(),
                    ),
                    label:
                        '${_phase(phase)} ${_stageView(context, phase, report.stages.where((s) => s.phase == phase).toList()).label}',
                  ),
              ],
            ),
            if (alerts.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              Text(
                alerts.join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.statusDegraded,
                ),
              ),
            ],
            const SizedBox(height: AppSpace.sm),
            Text(
              '${_checkedAt(report.checkedAt)}${report.canCancelRequest == false ? ' · 仅能停止等待' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        children: [
          for (final stage in report.stages)
            Padding(
              padding: const EdgeInsets.only(
                top: AppSpace.sm,
                bottom: AppSpace.sm,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: AppSpace.sm,
                      runSpacing: AppSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Icon(
                          _stageView(context, stage.phase, [stage]).icon,
                          color: _stageView(context, stage.phase, [
                            stage,
                          ]).color,
                          size: 20,
                        ),
                        Text(
                          '${_phase(stage.phase)}${stage.category == null ? '' : ' / ${redactLogText(stage.category!)}'}',
                          style: theme.textTheme.titleSmall,
                        ),
                        _StatusLabel(
                          view: _stageView(context, stage.phase, [stage]),
                          label: _stageView(context, stage.phase, [
                            stage,
                          ]).label,
                        ),
                        Text(
                          '${stage.elapsed.inMilliseconds} ms',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    if (stage.itemCount > 0 || stage.categoryCount > 0)
                      Padding(
                        padding: const EdgeInsets.only(
                          top: AppSpace.xs,
                          left: AppSpace.xl,
                        ),
                        child: Text(
                          [
                            if (stage.itemCount > 0) '内容 ${stage.itemCount} 条',
                            if (stage.categoryCount > 0)
                              '分类 ${stage.categoryCount} 个',
                          ].join(' · '),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    if (stage.reason != null)
                      Padding(
                        padding: const EdgeInsets.only(
                          top: AppSpace.xs,
                          left: AppSpace.xl,
                        ),
                        child: SelectableText(
                          redactLogText(stage.reason!),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
