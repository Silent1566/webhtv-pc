import 'package:flutter/material.dart';

import '../core/navigation_playback.dart';
import '../core/site_group.dart';
import '../state/app_state.dart';
import 'settings_layout.dart';
import 'tokens.dart';

const _navigationPlaybackModeOrder = [
  NavigationPlaybackMode.autoPlay,
  NavigationPlaybackMode.legacy,
  NavigationPlaybackMode.search,
  NavigationPlaybackMode.sourceAware,
];

String navigationPlaybackModeLabel(NavigationPlaybackMode mode) =>
    switch (mode) {
      NavigationPlaybackMode.legacy => '手动找源',
      NavigationPlaybackMode.sourceAware => '按源设置',
      NavigationPlaybackMode.autoPlay => '自动找源',
      NavigationPlaybackMode.search => '直接搜索',
    };

String _navigationPlaybackModeOptionLabel(NavigationPlaybackMode mode) =>
    switch (mode) {
      NavigationPlaybackMode.autoPlay => '自动找源（推荐）',
      NavigationPlaybackMode.legacy => '手动找源',
      NavigationPlaybackMode.search => '直接搜索',
      NavigationPlaybackMode.sourceAware => '按源设置（兼容）',
    };

String navigationPlaybackSummary(AppState state) {
  final settings = state.navigationPlaybackSettings;
  final scope = state.navigationPlaybackScopeKey.isEmpty
      ? '未加载配置'
      : state.navigationPlaybackSelection.allSources
      ? '全部来源'
      : '自定义来源';
  final quality = settings.preferCompleteSources
      ? '完整度 ≥${settings.minEpisodeCompletenessPercent}%'
      : '集数完整度优先已关闭';
  return '${navigationPlaybackModeLabel(settings.mode)} · $scope · 最多 ${settings.maxMatchedSources} 个来源 · $quality';
}

class NavigationPlaybackSettingsPage extends StatefulWidget {
  const NavigationPlaybackSettingsPage({super.key, required this.state});
  final AppState state;

  @override
  State<NavigationPlaybackSettingsPage> createState() =>
      _NavigationPlaybackSettingsPageState();
}

class _NavigationPlaybackSettingsPageState
    extends State<NavigationPlaybackSettingsPage> {
  late final TextEditingController _maxSources;
  late final TextEditingController _minCompleteness;
  final _filter = TextEditingController();
  bool _saving = false;
  bool _selectedOnly = false;
  String? _maxSourcesError;
  String? _minCompletenessError;
  final _reorderFocus = <String, FocusNode>{};
  final _modeField = GlobalKey<FormFieldState<NavigationPlaybackMode>>();
  late int _acceptedMaxSources;
  late int _acceptedMinCompleteness;

  @override
  void initState() {
    super.initState();
    _acceptedMaxSources =
        widget.state.navigationPlaybackSettings.maxMatchedSources;
    _maxSources = TextEditingController(text: '$_acceptedMaxSources');
    _acceptedMinCompleteness =
        widget.state.navigationPlaybackSettings.minEpisodeCompletenessPercent;
    _minCompleteness = TextEditingController(text: '$_acceptedMinCompleteness');
  }

  @override
  void dispose() {
    _maxSources.dispose();
    _minCompleteness.dispose();
    _filter.dispose();
    for (final node in _reorderFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  Future<void> _save(
    NavigationPlaybackSettings next, {
    bool commitMaxSources = false,
    bool commitMinCompleteness = false,
  }) async {
    if (_saving) return;
    setState(() {
      _saving = true;
    });
    final ok = await widget.state.setNavigationPlaybackSettings(next);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (commitMaxSources) {
        _acceptedMaxSources =
            widget.state.navigationPlaybackSettings.maxMatchedSources;
        _maxSources.text = '$_acceptedMaxSources';
        _maxSourcesError = null;
      }
      if (commitMinCompleteness) {
        _acceptedMinCompleteness = widget
            .state
            .navigationPlaybackSettings
            .minEpisodeCompletenessPercent;
        _minCompleteness.text = '$_acceptedMinCompleteness';
        _minCompletenessError = null;
      }
    });
    if (!ok) {
      _modeField.currentState?.didChange(
        widget.state.navigationPlaybackSettings.mode,
      );
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            closeIconColor: Theme.of(context).colorScheme.onSurface,
            content: const Text('保存失败，已恢复上次保存的设置'),
          ),
        );
    }
  }

  Future<void> _saveMaxSources([int? preset]) async {
    final value = preset ?? int.tryParse(_maxSources.text.trim());
    if (value == null || value < 1 || value > 20) {
      setState(() {
        _maxSourcesError = '请输入 1–20 的整数';
      });
      return;
    }
    setState(() {
      _maxSourcesError = null;
    });
    await _save(
      widget.state.navigationPlaybackSettings.copyWith(
        maxMatchedSources: value,
      ),
      commitMaxSources: true,
    );
  }

  Future<void> _saveMinCompleteness() async {
    final value = int.tryParse(_minCompleteness.text.trim());
    if (value == null || value < 1 || value > 100) {
      setState(() {
        _minCompletenessError = '请输入 1–100 的整数百分比';
      });
      return;
    }
    setState(() {
      _minCompletenessError = null;
    });
    await _save(
      widget.state.navigationPlaybackSettings.copyWith(
        minEpisodeCompletenessPercent: value,
      ),
      commitMinCompleteness: true,
    );
  }

  Future<void> _saveSelection(NavigationSourceSelection next) async {
    final state = widget.state;
    final scope = state.navigationPlaybackScopeKey;
    if (scope.isEmpty) return;
    await _save(state.navigationPlaybackSettings.withConfig(scope, next));
  }

  FocusNode _sourceFocus(String siteKey, String direction) =>
      _reorderFocus.putIfAbsent(
        '${widget.state.navigationPlaybackScopeKey}/$siteKey/$direction',
        () => FocusNode(),
      );

  Future<void> _reorder(List<String> keys, int from, int to) async {
    if (_saving) return;
    final scope = widget.state.navigationPlaybackScopeKey;
    final siteKey = keys[from];
    final up = _sourceFocus(siteKey, 'up');
    final down = _sourceFocus(siteKey, 'down');
    final restore = up.hasFocus
        ? 'up'
        : down.hasFocus
        ? 'down'
        : null;
    final order = List<String>.of(keys);
    final key = order.removeAt(from);
    order.insert(to, key);
    final selection = widget.state.navigationPlaybackSelection;
    order.addAll(
      selection.prioritySiteKeys.where((key) => !order.contains(key)),
    );
    await _saveSelection(selection.copyWith(prioritySiteKeys: order));
    if (!mounted ||
        restore == null ||
        scope != widget.state.navigationPlaybackScopeKey) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final currentFocus = FocusManager.instance.primaryFocus;
      if (currentFocus != null &&
          currentFocus != up &&
          currentFocus != down &&
          currentFocus is! FocusScopeNode) {
        return;
      }
      final accepted = widget.state.navigationPlaybackSources
          .map((option) => option.site.key)
          .toList();
      final position = accepted.indexOf(siteKey);
      if (position < 0) return;
      final direction = restore == 'up' && position == 0
          ? 'down'
          : restore == 'down' && position == accepted.length - 1
          ? 'up'
          : restore;
      _sourceFocus(siteKey, direction).requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.state,
    builder: (context, _) {
      final state = widget.state;
      final settings = state.navigationPlaybackSettings;
      if (_acceptedMaxSources != settings.maxMatchedSources) {
        _acceptedMaxSources = settings.maxMatchedSources;
        _maxSources.text = '$_acceptedMaxSources';
        _maxSourcesError = null;
      }
      if (_acceptedMinCompleteness != settings.minEpisodeCompletenessPercent) {
        _acceptedMinCompleteness = settings.minEpisodeCompletenessPercent;
        _minCompleteness.text = '$_acceptedMinCompleteness';
        _minCompletenessError = null;
      }
      final selection = state.navigationPlaybackSelection;
      final hasConfig = state.navigationPlaybackScopeKey.isNotEmpty;
      final sources = state.navigationPlaybackSources;
      final keys = sources.map((option) => option.site.key).toList();
      final query = _filter.text.trim().toLowerCase();
      final filtered = query.isNotEmpty || _selectedOnly;
      final visible = sources.where((option) {
        final groups = siteGroupsOf(
          option.site.name,
          rules: state.siteGroupSettings.enabledRules,
        );
        return (!filtered ||
                query.isEmpty ||
                '${option.site.name} ${groups.join(' ')}'
                    .toLowerCase()
                    .contains(query)) &&
            (!_selectedOnly || selection.includes(option.site.key));
      }).toList();
      final candidates = sources
          .where(
            (option) => option.enabled && selection.includes(option.site.key),
          )
          .length;
      final enabled = !_saving;
      return SettingsDetailScaffold(
        key: const ValueKey('navigation-playback-settings-page'),
        title: '导航站播放与找源',
        wallpaperUrl: state.config?.wallpaper,
        description: '改动即时保存，对下一轮播放生效；普通可播放站点沿用原行为。',
        children: [
          if (_saving)
            Padding(
              padding: EdgeInsets.only(bottom: AppSpace.md),
              child: Semantics(liveRegion: true, child: Text('正在保存…')),
            ),
          SettingsSection(
            title: '导航站播放模式',
            children: [
              KeyedSubtree(
                key: const ValueKey('navigation-mode'),
                child: DropdownButtonFormField<NavigationPlaybackMode>(
                  key: _modeField,
                  initialValue: settings.mode,
                  decoration: const InputDecoration(labelText: '播放模式'),
                  isExpanded: true,
                  items: [
                    for (final mode in _navigationPlaybackModeOrder)
                      DropdownMenuItem(
                        value: mode,
                        child: Text(_navigationPlaybackModeOptionLabel(mode)),
                      ),
                  ],
                  onChanged: enabled
                      ? (mode) {
                          if (mode != null) {
                            _save(settings.copyWith(mode: mode));
                          }
                        }
                      : null,
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              Text(switch (settings.mode) {
                NavigationPlaybackMode.autoPlay =>
                  '打开详情后自动查找来源，找到线路逐条显示；点击播放或选集才播放。',
                NavigationPlaybackMode.legacy => '打开详情后手动查找并选择来源，不主动搜索。',
                NavigationPlaybackMode.search => '按片名打开搜索结果，由你选择来源；保留季度和集数。',
                NavigationPlaybackMode.sourceAware =>
                  '按站点属性处理：导航源按片名搜索，由你选择播放来源；普通播放源照常进入详情播放。',
              }),
            ],
          ),
          SettingsSection(
            title: '自动找源',
            description: '以下为全局设置，不随点播配置切换。自动找源不受原导航站换源开关限制，目标来源仍须满足资格要求。',
            children: [
              TextField(
                key: const ValueKey('navigation-max-sources'),
                controller: _maxSources,
                enabled: enabled,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: '最多匹配来源',
                  helperText: '1–20 个，默认 3 个；只计同一作品、有可用选集的独立站源，线路不重复计数。',
                  helperMaxLines: 3,
                  errorText: _maxSourcesError,
                ),
                onSubmitted: (_) => _saveMaxSources(),
              ),
              const SizedBox(height: AppSpace.sm),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.tonal(
                    key: const ValueKey('navigation-max-sources-save'),
                    onPressed: enabled ? () => _saveMaxSources() : null,
                    child: const Text('应用来源数'),
                  ),
                  for (final count in [1, 3, 5, 10])
                    TextButton(
                      key: ValueKey('navigation-max-sources-preset-$count'),
                      onPressed: enabled ? () => _saveMaxSources(count) : null,
                      child: Text('$count 个'),
                    ),
                ],
              ),
              const Text('达到上限即停止剩余搜索；优先开启时只计达到完整度门槛的来源。'),
              const SizedBox(height: AppSpace.md),
              SwitchListTile(
                key: const ValueKey('navigation-prefer-complete'),
                contentPadding: EdgeInsets.zero,
                title: const Text('集数完整度优先'),
                subtitle: const Text('优先收齐达标来源；少集来源仅在本轮结束、没有更好结果时按完整度补位。'),
                value: settings.preferCompleteSources,
                onChanged: enabled
                    ? (value) =>
                          _save(settings.copyWith(preferCompleteSources: value))
                    : null,
              ),
              const SizedBox(height: AppSpace.sm),
              TextField(
                key: const ValueKey('navigation-min-completeness'),
                controller: _minCompleteness,
                enabled: enabled && settings.preferCompleteSources,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: '最低集数完整度',
                  suffixText: '%',
                  helperText:
                      '1–100%，默认 80%；已知时按同一季度的已播集数计算，否则按该季总集数；无法可靠比较时不拦截。',
                  helperMaxLines: 3,
                  errorText: _minCompletenessError,
                ),
                onSubmitted: (_) => _saveMinCompleteness(),
              ),
              const SizedBox(height: AppSpace.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonal(
                  key: const ValueKey('navigation-min-completeness-save'),
                  onPressed: enabled && settings.preferCompleteSources
                      ? () => _saveMinCompleteness()
                      : null,
                  child: const Text('应用完整度'),
                ),
              ),
              const Text(
                '来源并行匹配，受现有搜索线程数约束；后台收集不抢播。默认项播放时优先使用达标且有目标集的来源；手动选择线路只播放该线路。',
              ),
            ],
          ),
          SettingsSection(
            title: '自动找源来源',
            description: hasConfig
                ? '当前配置：${state.activeRecord?.name ?? state.config?.name ?? state.navigationPlaybackScopeKey} · $candidates 个合格候选'
                : '尚未加载点播配置。全局设置仍可使用；加载配置后才能选择和排序来源。',
            children: [
              SwitchListTile(
                key: const ValueKey('navigation-all-sources'),
                contentPadding: EdgeInsets.zero,
                title: const Text('使用全部来源'),
                subtitle: Text(
                  selection.allSources
                      ? '全部模式：新增合格来源自动纳入。'
                      : '自定义模式：仅使用勾选来源，新增来源不自动勾选。',
                ),
                value: selection.allSources,
                onChanged: hasConfig && enabled
                    ? (value) =>
                          _saveSelection(selection.copyWith(allSources: value))
                    : null,
              ),
              if (hasConfig && !selection.allSources && candidates == 0)
                Semantics(
                  liveRegion: true,
                  child: const Text(
                    '未选自动找源来源，本轮不会自动匹配；你仍可主动搜索。不可用的勾选来源仍保留你的选择。',
                  ),
                ),
              const SizedBox(height: AppSpace.sm),
              const Text(
                '此范围只约束自动匹配；主动搜索仍使用全部可搜索来源。此顺序仅影响自动找源，不改变配置、站点列表或普通搜索。',
              ),
              const SizedBox(height: AppSpace.md),
              TextField(
                key: const ValueKey('navigation-source-filter'),
                controller: _filter,
                enabled: hasConfig && enabled,
                decoration: const InputDecoration(
                  labelText: '搜索来源名称或分组',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: AppSpace.sm),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                children: [
                  FilterChip(
                    label: const Text('仅看已选'),
                    selected: _selectedOnly,
                    onSelected: hasConfig && enabled
                        ? (value) => setState(() => _selectedOnly = value)
                        : null,
                  ),
                  TextButton(
                    key: const ValueKey('navigation-select-all'),
                    onPressed: hasConfig && enabled
                        ? () => _saveSelection(
                            selection.copyWith(
                              allSources: false,
                              selectedSiteKeys: {
                                ...selection.selectedSiteKeys,
                                ...sources
                                    .where((option) => option.enabled)
                                    .map((option) => option.site.key),
                              },
                            ),
                          )
                        : null,
                    child: const Text('全选合格来源'),
                  ),
                  TextButton(
                    key: const ValueKey('navigation-clear-selection'),
                    onPressed: hasConfig && enabled
                        ? () => _saveSelection(
                            selection.copyWith(
                              allSources: false,
                              selectedSiteKeys: {},
                            ),
                          )
                        : null,
                    child: const Text('取消选择'),
                  ),
                  TextButton(
                    key: const ValueKey('navigation-restore-order'),
                    onPressed: hasConfig && enabled
                        ? () => _saveSelection(
                            selection.copyWith(prioritySiteKeys: []),
                          )
                        : null,
                    child: const Text('恢复配置顺序'),
                  ),
                  TextButton(
                    key: const ValueKey('navigation-restore-all'),
                    onPressed: hasConfig && enabled
                        ? () => _saveSelection(
                            selection.copyWith(allSources: true),
                          )
                        : null,
                    child: const Text('恢复全部来源'),
                  ),
                ],
              ),
              if (hasConfig && filtered)
                const Text('筛选期间暂停排序；清除搜索并关闭“仅看已选”后，可拖动手柄或使用上移／下移。'),
              if (hasConfig && visible.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
                  child: Text(
                    sources.isEmpty ? '当前配置没有来源。' : '没有符合筛选的来源；隐藏来源的选择与顺序保持不变。',
                  ),
                ),
              ReorderableListView.builder(
                key: ValueKey(
                  'navigation-source-list-${state.navigationPlaybackScopeKey}',
                ),
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: visible.length,
                onReorderItem: (from, to) {
                  if (!enabled || filtered) return;
                  _reorder(keys, from, to);
                },
                itemBuilder: (context, index) {
                  final option = visible[index];
                  final site = option.site;
                  final position = keys.indexOf(site.key);
                  final groups = siteGroupsOf(
                    site.name,
                    rules: state.siteGroupSettings.enabledRules,
                  );
                  final reorderEnabled = !filtered;
                  return Padding(
                    key: ValueKey('navigation-source-row-${site.key}'),
                    padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          label: '自动找源来源 ${site.name}',
                          child: Checkbox(
                            key: ValueKey(
                              'navigation-source-check-${site.key}',
                            ),
                            value: selection.includes(site.key),
                            onChanged: enabled && option.enabled
                                ? (value) {
                                    final selected = selection.allSources
                                        ? sources
                                              .map((option) => option.site.key)
                                              .toSet()
                                        : selection.selectedSiteKeys.toSet();
                                    value == true
                                        ? selected.add(site.key)
                                        : selected.remove(site.key);
                                    _saveSelection(
                                      selection.copyWith(
                                        allSources: false,
                                        selectedSiteKeys: selected,
                                      ),
                                    );
                                  }
                                : null,
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: AppSpace.sm),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${position + 1}. ${site.name}',
                                  style: Theme.of(context).textTheme.bodyLarge,
                                ),
                                if (groups.isNotEmpty)
                                  Text(
                                    groups.join(' · '),
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                Text(
                                  option.disabledReason ?? '可用于自动匹配',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                        Column(
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  key: ValueKey(
                                    'navigation-source-up-${site.key}',
                                  ),
                                  focusNode: _sourceFocus(site.key, 'up'),
                                  tooltip: '上移 ${site.name}',
                                  icon: const Icon(
                                    Icons.arrow_upward,
                                    size: 18,
                                  ),
                                  onPressed: reorderEnabled && position > 0
                                      ? () => _reorder(
                                          keys,
                                          position,
                                          position - 1,
                                        )
                                      : null,
                                ),
                                IconButton(
                                  key: ValueKey(
                                    'navigation-source-down-${site.key}',
                                  ),
                                  focusNode: _sourceFocus(site.key, 'down'),
                                  tooltip: '下移 ${site.name}',
                                  icon: const Icon(
                                    Icons.arrow_downward,
                                    size: 18,
                                  ),
                                  onPressed:
                                      reorderEnabled &&
                                          position < keys.length - 1
                                      ? () => _reorder(
                                          keys,
                                          position,
                                          position + 1,
                                        )
                                      : null,
                                ),
                              ],
                            ),
                            ReorderableDragStartListener(
                              index: index,
                              enabled: enabled && reorderEnabled,
                              child: Semantics(
                                label: '拖动调整 ${site.name} 的自动找源优先级',
                                child: Tooltip(
                                  message: '拖动排序（仅此手柄）',
                                  child: SizedBox(
                                    key: ValueKey(
                                      'navigation-source-drag-${site.key}',
                                    ),
                                    width: 48,
                                    height: 40,
                                    child: Icon(
                                      Icons.drag_handle,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                                  ),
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
          ),
        ],
      );
    },
  );
}
