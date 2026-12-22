import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/search_result_aggregator.dart';
import 'glass_dialog.dart';
import 'tokens.dart';

/// Receives fresh original sources throughout a running search. The dialog does
/// not own playback/navigation; the selected object returns to the original host.
Future<AggregateSearchSource?> showAggregateSearchSourceDialog({
  required BuildContext context,
  required ValueListenable<List<AggregateSearchSource>> sources,
  required String title,
}) => showGlassDialog<AggregateSearchSource>(
  context: context,
  builder: (context) => ValueListenableBuilder(
    valueListenable: sources,
    builder: (context, items, _) => GlassAlertDialog(
      key: const ValueKey('aggregate-search-source-dialog'),
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      insetPadding: const EdgeInsets.all(AppSpace.lg),
      content: SizedBox(
        width: 480,
        height: math.min(360, MediaQuery.sizeOf(context).height * .5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${items.map((source) => source.siteKey).toSet().length}个源 · ${items.length}个条目',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: glassSecondaryInk(context)),
            ),
            const SizedBox(height: AppSpace.sm),
            Expanded(
              child: items.isEmpty
                  ? const Center(child: Text('本次搜索已结束，请关闭后重新选择结果。'))
                  : ListView.separated(
                      itemCount: items.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final source = items[index];
                        final vod = source.vod;
                        final details = <String>[
                          if (vod.vodYear?.trim().isNotEmpty ?? false)
                            vod.vodYear!.trim(),
                          if (vod.vodRemarks?.trim().isNotEmpty ?? false)
                            vod.vodRemarks!.trim(),
                          if (vod.vodName != title) vod.vodName,
                        ];
                        return ListTile(
                          key: ValueKey(
                            'aggregate-source-${source.siteKey}-${vod.vodId}',
                          ),
                          contentPadding: EdgeInsets.zero,
                          autofocus: index == 0,
                          title: Text(
                            source.siteName,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: details.isEmpty
                              ? null
                              : Text(
                                  details.join(' · '),
                                  style: TextStyle(
                                    color: glassSecondaryInk(context),
                                  ),
                                ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context).pop(source),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    ),
  ),
);
