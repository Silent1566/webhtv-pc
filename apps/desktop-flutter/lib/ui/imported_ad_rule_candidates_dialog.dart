import 'package:flutter/material.dart';

import '../core/ad_rule_library.dart';
import '../core/imported_ad_rule_candidates.dart';
import 'tokens.dart';

class ImportedAdRuleCandidatesDialog extends StatefulWidget {
  const ImportedAdRuleCandidatesDialog({
    super.key,
    required this.store,
    required this.library,
  });

  final ImportedAdRuleCandidateStore store;
  final AdRuleLibraryStore library;

  @override
  State<ImportedAdRuleCandidatesDialog> createState() =>
      _ImportedAdRuleCandidatesDialogState();
}

class _ImportedAdRuleCandidatesDialogState
    extends State<ImportedAdRuleCandidatesDialog> {
  final Set<String> _selected = {};
  String? _feedback;
  bool _failed = false;

  void _apply({bool ignore = false, bool enabled = false}) {
    if (!widget.store.writable ||
        (!ignore && !widget.library.writable) ||
        _selected.isEmpty) {
      return;
    }
    final requested = _selected.length;
    final count = ignore
        ? widget.store.ignoreCandidates(_selected.toList())
        : widget.store.importCandidates(
            _selected.toList(),
            library: widget.library,
            enabled: enabled,
          );
    setState(() {
      final pendingIds = widget.store.pending.map((entry) => entry.id).toSet();
      _selected.retainAll(pendingIds);
      _failed = count != requested;
      if (_failed) {
        _feedback =
            '未完成：已处理 $count / $requested 条候选。'
            '检查文件权限后重试。'
            '${ignore ? '' : '部分规则可能已写入规则库；重试不会覆盖已有规则。'}';
      } else if (ignore) {
        _feedback = '已忽略 $count 条候选';
      } else {
        _feedback =
            '已处理 $count 条候选；'
            '${enabled ? '新规则已导入并启用' : '新规则已导入，保持关闭'}。已有规则保持原设置。';
      }
    });
  }

  Future<void> _recover() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重新开始候选收集？'),
        content: const Text(
          '会先将候选原文件保留为 .corrupt-<时间戳> 备份，再重建空候选库。'
          '已导入的本地规则不受影响；刷新订阅后可重新收集候选。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认重新开始'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final backup = widget.store.backupAndStartOver();
    setState(() {
      _selected.clear();
      _failed = backup == null;
      _feedback = backup == null
          ? '重新开始失败，原候选文件未覆盖。检查文件权限后重试。'
          : '已重新开始，原文件备份在 $backup';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = widget.store.pending;
    final writable = widget.store.writable;
    final canAct = writable && _selected.isNotEmpty;
    final canImport = canAct && widget.library.writable;
    final allSelected =
        pending.isNotEmpty &&
        pending.every((entry) => _selected.contains(entry.id));
    return AlertDialog(
      title: Text('订阅规则候选（${pending.length}）'),
      content: SizedBox(
        width: 760,
        height: MediaQuery.sizeOf(context).height * .65,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('自动收集，仅供确认，不会自动启用。默认导入后保持关闭。'),
            const SizedBox(height: AppSpace.xs),
            Text(
              '这里只管理尚未导入的候选；当前配置自带 ads / hlsRules 仍可能按原设置生效，'
              '忽略候选不会停用这些内联规则。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpace.sm),
            Expanded(
              child: ListView(
                children: [
                  if (!writable) ...[
                    Text(
                      '候选文件无法读取，已停止写入以保护原文件。',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                    const SizedBox(height: AppSpace.sm),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: _recover,
                        icon: const Icon(Icons.restore_page_outlined),
                        label: const Text('备份候选文件并重新开始'),
                      ),
                    ),
                  ],
                  if (!widget.library.writable) ...[
                    Text(
                      '本地规则库无法写入，导入已停用。请返回规则库备份原文件并重新开始。',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                    const SizedBox(height: AppSpace.sm),
                  ],
                  if (_feedback != null) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _feedback!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: _failed
                              ? theme.colorScheme.error
                              : theme.colorScheme.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpace.md),
                  ],
                  if (pending.isEmpty && writable)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: AppSpace.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('暂无待确认候选'),
                          SizedBox(height: AppSpace.sm),
                          Text('导入或刷新订阅时会收集可安全识别的广告规则。已导入或忽略的内容不再列出。'),
                        ],
                      ),
                    ),
                  for (final candidate in pending)
                    _candidateTile(candidate, writable),
                ],
              ),
            ),
            if (pending.isNotEmpty)
              Row(
                children: [
                  Checkbox(
                    key: const ValueKey('candidate-select-all'),
                    value: allSelected,
                    semanticLabel: '全选候选',
                    onChanged: writable
                        ? (value) => setState(() {
                            _selected.clear();
                            if (value == true) {
                              _selected.addAll(
                                pending.map((entry) => entry.id),
                              );
                            }
                          })
                        : null,
                  ),
                  const Text('全选'),
                  const SizedBox(width: AppSpace.md),
                  Text('已选 ${_selected.length} / ${pending.length}'),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_feedback == null ? '取消' : '关闭'),
        ),
        TextButton(
          onPressed: canAct ? () => _apply(ignore: true) : null,
          child: const Text('忽略'),
        ),
        OutlinedButton(
          onPressed: canImport ? () => _apply(enabled: true) : null,
          child: const Text('导入并启用'),
        ),
        FilledButton(
          onPressed: canImport ? _apply : null,
          child: const Text('导入（默认关闭）'),
        ),
      ],
    );
  }

  Widget _candidateTile(ImportedAdRuleCandidate candidate, bool writable) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              key: ValueKey('candidate-select-${candidate.id}'),
              value: _selected.contains(candidate.id),
              semanticLabel: '选择 ${candidate.name}',
              onChanged: writable
                  ? (value) => setState(() {
                      if (value == true) {
                        _selected.add(candidate.id);
                      } else {
                        _selected.remove(candidate.id);
                      }
                    })
                  : null,
            ),
            Expanded(
              child: ExpansionTile(
                key: ValueKey('candidate-details-${candidate.id}'),
                tilePadding: const EdgeInsets.only(right: AppSpace.sm),
                childrenPadding: const EdgeInsets.only(
                  bottom: AppSpace.md,
                  right: AppSpace.md,
                ),
                expandedAlignment: Alignment.centerLeft,
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                title: Text(candidate.name),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(candidate.sourceConfigName),
                    Text(
                      '${candidate.riskLevel == 'low' ? '低' : '中'}风险 · ${candidate.sourceType}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      '识别依据：${candidate.reasons.isNotEmpty
                          ? candidate.reasons.join('；')
                          : candidate.sourceType == 'ads'
                          ? '来自订阅配置 ads 广告主机列表'
                          : '来源规则字段映射到本地分片规则'}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
                children: [
                  if (candidate.sourceRuleName.isNotEmpty)
                    _detail('来源规则', [candidate.sourceRuleName]),
                  _detail(
                    candidate.sourceType == 'ads' ? '广告域名' : '清单适用域（不是广告主机）',
                    candidate.hosts,
                  ),
                  if (candidate.sourceType == 'rules') ...[
                    _detail('广告匹配（segmentUrlRegex）', candidate.regex),
                    _detail('正片保护（excludeUrlRegex）', candidate.exclude),
                  ],
                ],
              ),
            ),
          ],
        ),
        const Divider(height: 1),
      ],
    );
  }

  Widget _detail(String label, List<String> values) => Padding(
    padding: const EdgeInsets.only(top: AppSpace.sm),
    child: SelectableText(
      '$label：\n${values.isEmpty ? '无' : values.join('\n')}',
    ),
  );
}
