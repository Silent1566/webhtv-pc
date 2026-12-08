import 'package:flutter/material.dart';

import '../core/media_spec.dart';
import 'tokens.dart';

/// Shared presentation for explicit source claims and current measured values.
class MediaSpecBadges extends StatelessWidget {
  const MediaSpecBadges({
    super.key,
    this.source = const [],
    this.measured = const [],
  });

  final List<MediaSpecBadge> source;
  final List<MediaSpecBadge> measured;

  @override
  Widget build(BuildContext context) {
    final measuredKinds = measured.map((badge) => badge.kind).toSet();
    final remainingSource = source
        .where((badge) => !measuredKinds.contains(badge.kind))
        .toList();
    if (remainingSource.isEmpty && measured.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      key: const ValueKey('media-spec-badges'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (remainingSource.isNotEmpty)
          _SpecGroup(label: '来源标注', badges: remainingSource),
        if (remainingSource.isNotEmpty && measured.isNotEmpty)
          const SizedBox(height: AppSpace.sm),
        if (measured.isNotEmpty)
          _SpecGroup(label: '当前实测', badges: measured, measured: true),
      ],
    );
  }
}

class _SpecGroup extends StatelessWidget {
  const _SpecGroup({
    required this.label,
    required this.badges,
    this.measured = false,
  });

  final String label;
  final List<MediaSpecBadge> badges;
  final bool measured;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = theme.textTheme.bodySmall;
    final title = Text(
      label,
      style: style?.copyWith(color: scheme.onSurfaceVariant),
    );
    final values = Wrap(
      spacing: AppSpace.sm,
      runSpacing: AppSpace.sm,
      children: [
        for (final badge in badges)
          Container(
            key: ValueKey('media-spec-$label-${badge.kind.name}'),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.sm,
              vertical: AppSpace.xs,
            ),
            decoration: BoxDecoration(
              color: measured
                  ? scheme.surfaceContainerHigh
                  : scheme.surfaceContainerLow,
              borderRadius: AppRadius.smAll,
              border: Border.all(
                color: measured ? Colors.transparent : scheme.outlineVariant,
              ),
            ),
            child: Text(
              badge.label,
              style: style?.copyWith(
                color: measured ? scheme.onSurface : scheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: '$label：${badges.map((badge) => badge.label).join('、')}',
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked =
              constraints.maxWidth < 480 ||
              MediaQuery.textScalerOf(context).scale(12) >= 18;
          if (stacked) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                const SizedBox(height: AppSpace.sm),
                values,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.xs + 1),
                child: title,
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(child: values),
            ],
          );
        },
      ),
    );
  }
}
