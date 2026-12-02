import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/search_site_scope.dart';
import '../core/site_group.dart';

import 'glass_dialog.dart';
import 'tokens.dart';

/// Site metadata for the picker, independent of application state and requests.
class SearchSiteOption {
  const SearchSiteOption({
    required this.siteKey,
    required this.name,
    this.groups = const [],
    this.enabled = true,
    this.disabledReason,
  });

  final String siteKey;
  final String name;
  final List<String> groups;
  final bool enabled;
  final String? disabledReason;
}

/// Returns an explicit immutable selection, or null when dismissed.
Future<SearchSiteScope?> showSearchSiteSelector({
  required BuildContext context,
  required List<SearchSiteOption> sites,
  required SearchSiteScope initialScope,
}) => showGlassDialog<SearchSiteScope>(
  context: context,
  builder: (_) => _SearchSiteSelector(sites: sites, initialScope: initialScope),
);

class _SearchSiteSelector extends StatefulWidget {
  const _SearchSiteSelector({required this.sites, required this.initialScope});

  final List<SearchSiteOption> sites;
  final SearchSiteScope initialScope;

  @override
  State<_SearchSiteSelector> createState() => _SearchSiteSelectorState();
}

class _SearchSiteSelectorState extends State<_SearchSiteSelector> {
  final _filter = TextEditingController();
  late final List<SearchSiteOption> _sites;
  late final Set<String> _selected;
  late final Set<String> _groups;
  String _group = '';

  @override
  void initState() {
    super.initState();
    final byKey = <String, SearchSiteOption>{};
    for (final site in widget.sites) {
      final key = site.siteKey.trim();
      if (key.isNotEmpty) byKey.putIfAbsent(key, () => site);
    }
    _sites = List.unmodifiable(byKey.values);
    _groups = {for (final site in _sites) ...site.groups}..remove('');
    _selected = {
      for (final site in _sites)
        if (site.enabled && widget.initialScope.includes(site.siteKey))
          site.siteKey.trim(),
    };
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final inGroup = _sites.where(
      (site) => _group.isEmpty || site.groups.contains(_group),
    );
    final groupKeys = {
      for (final site in inGroup)
        if (site.enabled) site.siteKey.trim(),
    };
    final checked = _selected.intersection(groupKeys);
    final visible = inGroup
        .where(
          (site) => siteMatchesQuery(
            name: site.name,
            key: site.siteKey,
            query: _filter.text,
          ),
        )
        .toList();
    return GlassAlertDialog(
      key: const ValueKey('search-site-selector'),
      title: const Text('选择搜索站点'),
      insetPadding: const EdgeInsets.all(AppSpace.lg),
      content: SizedBox(
        width: 480,
        height: math.min(376, MediaQuery.sizeOf(context).height * 0.6),
        child: CustomScrollView(
          key: const ValueKey('search-site-list'),
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const ValueKey('search-site-filter'),
                    controller: _filter,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: '筛选站点',
                      prefixIcon: Icon(Icons.search),
                      isDense: true,
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  Wrap(
                    spacing: AppSpace.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_groups.isNotEmpty) _groupMenu(context),
                      Text(
                        '已选 ${checked.length} / ${groupKeys.length}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: glassSecondaryInkOf(theme),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('search-site-all'),
                        onPressed: groupKeys.isEmpty
                            ? null
                            : () => setState(() => _selected.addAll(groupKeys)),
                        child: Text(_group.isEmpty ? '全选' : '全选本组'),
                      ),
                      TextButton(
                        key: const ValueKey('search-site-clear'),
                        onPressed: checked.isEmpty
                            ? null
                            : () => setState(
                                () => _selected.removeAll(groupKeys),
                              ),
                        child: Text(_group.isEmpty ? '清空' : '清空本组'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (visible.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.lg),
                  child: Center(
                    child: Text(groupKeys.isEmpty ? '没有可搜索的站点' : '没有匹配的站点'),
                  ),
                ),
              )
            else
              SliverList.builder(
                key: ValueKey(_group),
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final site = visible[index];
                  final key = site.siteKey.trim();
                  return CheckboxListTile(
                    key: ValueKey('search-site-check-$key'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(site.name),
                    subtitle: !site.enabled
                        ? Text(site.disabledReason ?? '不可搜索')
                        : null,
                    value: _selected.contains(key),
                    onChanged: !site.enabled
                        ? null
                        : (checked) => setState(() {
                            if (checked == true) {
                              _selected.add(key);
                            } else {
                              _selected.remove(key);
                            }
                          }),
                  );
                },
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('search-site-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('search-site-apply'),
          onPressed: () =>
              Navigator.of(context)
                  .pop(SearchSiteScope.only(checked, group: _group)),
          child: const Text('应用'),
        ),
      ],
    );
  }

  Widget _groupMenu(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      key: const ValueKey('search-site-group'),
      tooltip: '按站点分组搜索',
      position: PopupMenuPosition.under,
      initialValue: _group,
      color: scheme.surfaceContainerHigh,
      onSelected: (group) => setState(() => _group = group),
      itemBuilder: (_) => [
        const PopupMenuItem(
          key: ValueKey('search-site-all-groups'),
          value: '',
          child: Text('全部分组'),
        ),
        for (final group in _groups)
          PopupMenuItem(
            key: ValueKey('search-site-group-$group'),
            value: group,
            child: Text(group, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.sm,
          vertical: AppSpace.md,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 156),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  _group.isEmpty ? '全部分组' : '分组：$_group',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.arrow_drop_down, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}
