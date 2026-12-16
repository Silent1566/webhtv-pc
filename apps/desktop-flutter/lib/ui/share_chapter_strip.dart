import 'package:flutter/material.dart';

import '../core/protocol.dart';
import '../core/source_swap.dart';
import 'detail_control_palette.dart';
import 'scroll_behavior.dart';
import 'tokens.dart';

class ShareChapterStrip extends StatelessWidget {
  const ShareChapterStrip({
    super.key,
    required this.group,
    required this.selectedFlag,
    this.episodeCounts = const {},
    this.allSelected = false,
    this.onSelectAll,
    this.onChanged,
  });

  final SwapLineGroup group;
  final String selectedFlag;
  final Map<String, int> episodeCounts;
  final bool allSelected;
  final VoidCallback? onSelectAll;
  final ValueChanged<VodPlayLine>? onChanged;

  @override
  Widget build(BuildContext context) {
    if (!group.hasChapters) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Theme(
      data: detailChoiceTheme(theme),
      child: Material(
        type: MaterialType.transparency,
        child: Row(
          children: [
            Text('篇章', style: theme.textTheme.titleMedium),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: HorizontalMouseDrag(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      if (onSelectAll != null)
                        Padding(
                          padding: const EdgeInsets.only(right: AppSpace.sm),
                          child: ChoiceChip(
                            key: const ValueKey('share-chapter-all'),
                            selected: allSelected,
                            showCheckmark: false,
                            label: Text('全部（${group.totalEpisodeCount} 集）'),
                            onSelected: (_) => onSelectAll!(),
                          ),
                        ),
                      for (final line in group.displayChapters)
                        Padding(
                          padding: const EdgeInsets.only(right: AppSpace.sm),
                          child: Tooltip(
                            message: line.playbackFlag,
                            child: ChoiceChip(
                              key: ValueKey('share-chapter-${line.flag}'),
                              selected:
                                  !allSelected && line.flag == selectedFlag,
                              showCheckmark: false,
                              label: Text(
                                '${group.chapterName(line)}（${episodeCounts[line.flag] ?? line.episodes.length} 集）',
                              ),
                              onSelected: onChanged == null
                                  ? null
                                  : (_) => onChanged!(line),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
