import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/search_site_scope.dart';
import '../core/site_group.dart';
import '../state/app_state.dart';
import 'glass_dialog.dart';
import 'search_site_selector.dart';
import 'tokens.dart';

Future<void> showAggregateSearchSettings(
  BuildContext context,
  AppState state,
) => showGlassDialog<void>(
  context: context,
  builder: (context) => AnimatedBuilder(
    animation: state,
    builder: (context, _) {
      final sites = state.searchSiteItems.toList();
      final selected = state.aggregateSearchSiteKeys?.toSet();
      final count = sites
          .where((item) => selected == null || selected.contains(item.site.key))
          .length;
      Future<void> save({
        bool? aggregate,
        bool? merge,
        List<String>? keys,
      }) async {
        final ok = await state.setAggregateSearchPreferences(
          aggregate: aggregate,
          merge: merge,
          siteKeys: keys,
        );
        if (!ok && context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            const SnackBar(content: Text('聚合搜索设置保存失败，请检查配置目录权限')),
          );
        }
      }

      return GlassAlertDialog(
        key: const ValueKey('aggregate-search-settings'),
        title: const Text('聚合搜索'),
        insetPadding: const EdgeInsets.all(AppSpace.lg),
        scrollable: true,
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile.adaptive(
                key: const ValueKey('aggregate-search-all'),
                contentPadding: EdgeInsets.zero,
                title: const Text('默认全站搜索'),
                subtitle: const Text('关闭时优先搜索当前站点；不可搜索时回到全部站点。'),
                value: state.searchAggregate,
                onChanged: (value) => save(aggregate: value),
              ),
              const Divider(),
              SwitchListTile.adaptive(
                key: const ValueKey('aggregate-search-merge'),
                contentPadding: EdgeInsets.zero,
                title: const Text('合并同名结果'),
                subtitle: const Text('仅在多站「全部站点」视图合并；年份、季数和版本不同的作品分开显示。'),
                value: state.searchAggregateMerge,
                onChanged: (value) => save(merge: value),
              ),
              const Divider(),
              ListTile(
                key: const ValueKey('aggregate-search-sites'),
                contentPadding: EdgeInsets.zero,
                title: const Text('管理参与搜索站点'),
                subtitle: Text('已选 $count / ${sites.length} 个可搜索站点'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final scope = await showSearchSiteSelector(
                    context: context,
                    sites: [
                      for (final item in sites)
                        SearchSiteOption(
                          siteKey: item.site.key,
                          name: item.site.name,
                          groups: siteGroupsOf(
                            item.site.name,
                            rules: state.siteGroupSettings.enabledRules,
                          ),
                        ),
                    ],
                    initialScope: selected == null
                        ? const SearchSiteScope.all()
                        : SearchSiteScope.only(selected),
                  );
                  if (scope != null) {
                    final allKeys = {for (final item in sites) item.site.key};
                    final allSelected = setEquals(scope.siteKeys, allKeys);
                    await state.setAggregateSearchPreferences(
                      resetSiteKeys: allSelected,
                      siteKeys: allSelected
                          ? null
                          : scope.siteKeys?.toList() ?? [],
                    );
                  }
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('完成'),
          ),
        ],
      );
    },
  ),
);
