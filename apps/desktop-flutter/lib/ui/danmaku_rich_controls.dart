import 'package:flutter/material.dart';

import '../core/danmaku_style.dart';
import 'danmaku_rich_preview.dart';
import 'glass_dialog.dart';
import 'tokens.dart';

/// 弹层和设置页共用。除随机范围先在对话框里暂存外，所有调整即时生效。
class DanmakuRichControls extends StatelessWidget {
  const DanmakuRichControls({
    super.key,
    required this.keyPrefix,
    required this.style,
    required this.onChanged,
    this.fontFamily,
  });

  final String keyPrefix;
  final DanmakuStyle style;
  final ValueChanged<DanmakuStyle> onChanged;
  final String? fontFamily;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = style.richStyleEnabled;
    final labelStyle = theme.textTheme.bodyLarge?.copyWith(
      color: enabled ? null : theme.disabledColor,
    );
    final mask = style.activePrismMask;
    final effects = DanmakuPrismEffect.values;
    final count = effects.where((effect) => mask & effect.bit != 0).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: ValueKey('$keyPrefix-richStyleEnabled'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('特效弹幕'),
          value: enabled,
          onChanged: (value) =>
              onChanged(style.copyWith(richStyleEnabled: value)),
        ),
        Text('样式强度', style: labelStyle),
        Wrap(
          key: ValueKey('$keyPrefix-richStyleStrength'),
          spacing: AppSpace.sm,
          children: [
            for (final strength in DanmakuRichStrength.values)
              ChoiceChip(
                label: Text(switch (strength) {
                  DanmakuRichStrength.still => '静态',
                  DanmakuRichStrength.local => '局部微动',
                  DanmakuRichStrength.enhanced => '流光增强',
                  DanmakuRichStrength.prism => '炫动幻彩',
                }),
                selected: style.richStyleStrength == strength,
                onSelected: enabled
                    ? (_) =>
                          onChanged(style.copyWith(richStyleStrength: strength))
                    : null,
              ),
          ],
        ),
        if (enabled && style.richStyleStrength == DanmakuRichStrength.prism)
          SwitchListTile(
            key: ValueKey('$keyPrefix-prismRandom'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('随机特效'),
            value: style.prismRandom,
            onChanged: (value) => onChanged(style.copyWith(prismRandom: value)),
          ),
        if (mask != 0)
          ListTile(
            key: ValueKey('$keyPrefix-prismEffectRange'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text('随机范围（$count/${effects.length}）'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _pickEffects(context),
          ),
        if (enabled) ...[
          const SizedBox(height: AppSpace.sm),
          DanmakuRichPreview(
            key: ValueKey('$keyPrefix-richPreview'),
            style: style,
            fontFamily:
                fontFamily ??
                theme.textTheme.bodyMedium?.fontFamilyFallback?.firstOrNull,
          ),
        ],
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            Expanded(child: Text('带框比例', style: labelStyle)),
            Text(
              '${style.richStyleRatio}%',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: enabled
                    ? theme.colorScheme.onSurfaceVariant
                    : theme.disabledColor,
              ),
            ),
          ],
        ),
        Slider(
          key: ValueKey('$keyPrefix-richStyleRatio'),
          value: style.richStyleRatio.clamp(0, 100).toDouble(),
          max: 100,
          divisions: 20,
          semanticFormatterCallback: (value) => '带框比例 ${value.round()}%',
          onChanged: enabled
              ? (value) =>
                    onChanged(style.copyWith(richStyleRatio: value.round()))
              : null,
        ),
      ],
    );
  }

  Future<void> _pickEffects(BuildContext context) async {
    var draft = style.activePrismMask;
    final selection = await showGlassDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => GlassAlertDialog(
          title: const Text('随机范围（至少选一项）'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final effect in DanmakuPrismEffect.values)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(_effectName(effect)),
                    value: draft & effect.bit != 0,
                    onChanged: (_) => setState(() => draft ^= effect.bit),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () =>
                  setState(() => draft = DanmakuPrismEffect.allMask),
              child: const Text('全选'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: draft == 0
                  ? null
                  : () => Navigator.pop(context, draft),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted ||
        selection == null ||
        selection == style.prismEffectMask) {
      return;
    }
    onChanged(style.copyWith(prismEffectMask: selection));
  }
}

String _effectName(DanmakuPrismEffect effect) => switch (effect) {
  DanmakuPrismEffect.aurora => '极光幻彩',
  DanmakuPrismEffect.stars => '星河追光',
  DanmakuPrismEffect.arc => '赛博电弧',
  DanmakuPrismEffect.embers => '烈焰爆燃',
  DanmakuPrismEffect.wave => 'Q弹波浪',
  DanmakuPrismEffect.meteor => '流星拖尾',
  DanmakuPrismEffect.crystal => '水晶镭射',
  DanmakuPrismEffect.impact => '超能爆发',
  DanmakuPrismEffect.fan => '折扇开合',
  DanmakuPrismEffect.beat => '音浪节拍',
  DanmakuPrismEffect.bubbles => '泡泡上浮',
  DanmakuPrismEffect.orbit => '星环绕字',
};
