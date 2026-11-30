import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_motion.dart';
import 'glass_surface.dart';
import 'tokens.dart';

const double kShellDockBottomGap = 16;

/// Additional scroll-tail space, never a page viewport reservation.
const double kShellDockContentClearance = 96;

class ShellDock extends StatefulWidget {
  const ShellDock({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    this.updateCount = 0,
  }) : assert(selectedIndex >= 0 && selectedIndex < 8);

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final int updateCount;

  static const List<String> labels = [
    '首页',
    '点播',
    '直播',
    '搜索',
    '最近观看',
    '收藏',
    '追剧',
    '设置',
  ];

  @override
  State<ShellDock> createState() => _ShellDockState();
}

class _ShellDockState extends State<ShellDock> {
  static const _icons = [
    Icons.home_outlined,
    Icons.grid_view,
    Icons.live_tv,
    Icons.search,
    Icons.history,
    Icons.bookmark_border,
    Icons.star_border,
    Icons.tune,
  ];

  final _scrollController = ScrollController();
  final _focusNodes = List.generate(8, (i) => FocusNode(debugLabel: 'Dock $i'));
  int? _hovered;
  int? _focused;

  @override
  void dispose() {
    _scrollController.dispose();
    for (final node in _focusNodes) {
      node.dispose();
    }
    super.dispose();
  }

  void _reveal(int index) {
    final target = _focusNodes[index].context;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      alignment: .5,
      duration: reducedMotionOf(context) ? Duration.zero : AppMotion.fast,
      curve: AppMotion.ease,
    );
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final step = switch (key) {
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (step == 0) return KeyEventResult.ignored;
    final current = _focusNodes.indexWhere((node) => node.hasFocus);
    if (current < 0) return KeyEventResult.ignored;
    final next = (current + step) % _focusNodes.length;
    _focusNodes[next].requestFocus();
    _reveal(next);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = theme.extension<AppSemanticColors>()!;
    final reduced = reducedMotionOf(context);
    final labelStyle = theme.textTheme.labelMedium!.copyWith(
      fontSize: 12,
      height: 1.25,
      letterSpacing: 0,
      fontWeight: AppWeight.label,
    );
    final widths = ShellDock.labels.map((label) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = math.max(64.0, painter.width.ceilToDouble() + 24);
      painter.dispose();
      return width;
    }).toList();
    final naturalWidth = widths.fold<double>(24, (sum, width) => sum + width);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.min(naturalWidth, constraints.maxWidth);
        final scrolls = naturalWidth > width;
        return SizedBox(
          width: width,
          height: 80,
          child: GlassSurface(
            key: const ValueKey('shell-dock'),
            radius: 28,
            rimAlpha: 0,
            rimWash: 0,
            sheenAlpha: 0,
            saturation: .95,
            tintAlpha: scheme.brightness == Brightness.dark
                ? .68
                : AppGlass.tintAlphaDenseLight,
            padding: EdgeInsets.zero,
            child: Material(
              type: MaterialType.transparency,
              child: FocusTraversalGroup(
                policy: OrderedTraversalPolicy(),
                child: Focus(
                  canRequestFocus: false,
                  onKeyEvent: _onKeyEvent,
                  child: Scrollbar(
                    controller: _scrollController,
                    thumbVisibility: scrolls,
                    trackVisibility: scrolls,
                    interactive: true,
                    scrollbarOrientation: ScrollbarOrientation.bottom,
                    child: SingleChildScrollView(
                      controller: _scrollController,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: Row(
                        children: [
                          for (
                            var index = 0;
                            index < ShellDock.labels.length;
                            index++
                          ) ...[
                            if (index == 7) const SizedBox(width: 8),
                            _buildItem(
                              index,
                              widths[index],
                              labelStyle,
                              scheme,
                              colors,
                              reduced,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildItem(
    int index,
    double width,
    TextStyle labelStyle,
    ColorScheme scheme,
    AppSemanticColors colors,
    bool reduced,
  ) {
    final selected = index == widget.selectedIndex;
    final focused = _focused == index;
    final hovered = _hovered == index;
    final emphasized = !reduced && (hovered || focused);
    final foreground = selected ? colors.magnitude : colors.glassInkSecondary;
    final selectedFill = Color.alphaBlend(
      colors.magnitude.withValues(alpha: .06),
      scheme.brightness == Brightness.dark
          ? scheme.surfaceContainerHigh.withValues(alpha: .88)
          : scheme.surfaceContainerLow.withValues(alpha: .9),
    );
    final label = ShellDock.labels[index];
    final badge = index == 6 && widget.updateCount > 0;
    void activate() => widget.onDestinationSelected(index);

    return FocusTraversalOrder(
      order: NumericFocusOrder(index.toDouble()),
      child: Semantics(
        key: ValueKey('shell-dock-item-$index'),
        container: true,
        button: true,
        enabled: true,
        selected: selected,
        focusable: true,
        focused: focused,
        label: badge ? '$label，${widget.updateCount}项更新' : label,
        onTap: activate,
        excludeSemantics: true,
        child: SizedBox(
          width: width,
          height: 72,
          child: InkWell(
            focusNode: _focusNodes[index],
            excludeFromSemantics: true,
            borderRadius: BorderRadius.circular(20),
            onTap: activate,
            onHover: (hovered) =>
                setState(() => _hovered = hovered ? index : null),
            onFocusChange: (focused) {
              setState(
                () => _focused = focused
                    ? index
                    : (_focused == index ? null : _focused),
              );
              if (focused) _reveal(index);
            },
            focusColor: Colors.transparent,
            hoverColor: Colors.transparent,
            splashColor: colors.magnitude.withValues(alpha: .12),
            child: Stack(
              alignment: Alignment.center,
              fit: StackFit.expand,
              children: [
                if (selected || hovered || focused)
                  Positioned.fill(
                    left: 4,
                    right: 4,
                    top: 6,
                    bottom: 6,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: selected
                            ? selectedFill
                            : hovered
                            ? scheme.onSurface.withValues(alpha: .05)
                            : null,
                        borderRadius: BorderRadius.circular(20),
                        border: focused
                            ? Border.all(color: colors.magnitude, width: 1.5)
                            : null,
                      ),
                    ),
                  ),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Badge(
                      offset: const Offset(4, 2),
                      isLabelVisible: badge,
                      label: Text('${widget.updateCount}'),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: emphasized ? 1 : 0),
                        duration: reduced ? Duration.zero : AppMotion.fast,
                        curve: AppMotion.ease,
                        builder: (context, value, child) => Transform.translate(
                          offset: Offset(0, -3 * value),
                          child: Transform.scale(
                            scale: 1 + .15 * value,
                            child: child,
                          ),
                        ),
                        child: Icon(_icons[index], size: 24, color: foreground),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: labelStyle.copyWith(color: foreground),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
