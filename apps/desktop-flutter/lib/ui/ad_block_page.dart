/// 「设置 → 去广告」分类内容。
library;

import 'package:flutter/material.dart';

import '../core/ad_rule_library.dart';
import '../state/app_state.dart';
import 'ad_block_stats_page.dart';
import 'ad_rule_library_page.dart';
import 'settings_layout.dart';
import 'tokens.dart';

class AdBlockSettings extends StatelessWidget {
  const AdBlockSettings({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final library = state.adRuleLibrary;
    final enabledCount = library.entries.where((entry) => entry.enabled).length;
    final configHosts = state.config?.ads.length ?? 0;
    final configRules = state.config?.hlsRules.length ?? 0;
    final summary = state.adBlockSummary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          title: '开关',
          children: [
            SettingsRowList(
              children: [
                _switch(
                  context,
                  key: const ValueKey('ad-block-enabled'),
                  icon: Icons.block,
                  title: '启用广告规则',
                  subtitle: state.adBlockEnabled
                      ? '应用当前配置和本地规则库中的规则'
                      : '配置与本地规则已停用，不影响启发式开关',
                  value: state.adBlockEnabled,
                  onChanged: state.setAdBlockEnabled,
                ),
                _switch(
                  context,
                  key: const ValueKey('ad-block-heuristic'),
                  icon: Icons.auto_fix_high_outlined,
                  title: '规则没命中时使用启发式清洗',
                  subtitle: '单独开启，默认关闭。按少数派地址、短分组和广告标记推断，可能误删正片。',
                  value: state.adBlockHeuristicEnabled,
                  onChanged: state.setAdBlockHeuristicEnabled,
                ),
              ],
            ),
          ],
        ),
        SettingsSection(
          title: '规则来源',
          description: '当前配置：$configHosts 个广告主机 · $configRules 条 HLS 规则',
          children: [
            SettingsRowList(
              children: [
                SettingsNavRow(
                  key: const ValueKey('ad-block-rule-library-open'),
                  icon: Icons.rule_folder_outlined,
                  title: '本地规则库',
                  subtitleKey: const ValueKey('ad-block-rule-library-summary'),
                  subtitle: '${library.entries.length} 组规则 · $enabledCount 组启用',
                  onTap: () => _openRuleLibrary(context, library),
                ),
                if (library.loadError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpace.sm),
                    child: Text(
                      '规则库读取失败：${library.loadError}（已按空库打开，'
                      '保存前请先确认原文件）',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
        SettingsSection(
          title: '拦截',
          description: '统计只记「删掉的广告分片」，安全回退的请求不记账。',
          children: [
            SettingsRowList(
              children: [
                SettingsNavRow(
                  key: const ValueKey('ad-block-stats-open'),
                  icon: Icons.query_stats_outlined,
                  title: '拦截统计与日志',
                  subtitle: summary == null
                      ? '本次播放还没有拦截记录'
                      : '本次已拦 ${summary.removedSegments} 段 · '
                            '${summary.removedDurationSec.toStringAsFixed(1)} 秒'
                            '${summary.heuristic ? " · 启发式" : ""}',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          AdBlockStatsPage(service: state.adBlockStats),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }

  /// 规则库是纯存储而不是 `ChangeNotifier`：返回本页后统一重解析一次生效规则。
  Future<void> _openRuleLibrary(
    BuildContext context,
    AdRuleLibraryStore library,
  ) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AdRuleLibraryPage(
          store: library,
          candidateStore: state.importedAdRuleCandidates,
          effectiveRules: (entries) => resolveEffectiveRules(
            config: state.config,
            library: entries,
            adBlockEnabled: state.adBlockEnabled,
          ),
        ),
      ),
    );
    state.adRulesChanged();
  }

  /// 与设置页同一个开关行形态：leading 槽位 20、标题 bodyLarge、零内边距。
  Widget _switch(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final theme = Theme.of(context);
    return SwitchListTile(
      key: key,
      horizontalTitleGap: AppSpace.sm,
      secondary: SizedBox(width: 20, child: Icon(icon, size: 20)),
      contentPadding: EdgeInsets.zero,
      title: Text(title, style: theme.textTheme.bodyLarge),
      subtitle: Text(
        subtitle,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      value: value,
      onChanged: onChanged,
    );
  }
}
