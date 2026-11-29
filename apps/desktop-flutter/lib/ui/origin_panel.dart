import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'glass_dialog.dart';
import 'glass_widgets.dart';
import 'tokens.dart';

/// Captures an invoking control in the root navigator overlay's coordinates.
Rect? panelOriginRect(BuildContext context, GlobalKey anchorKey) {
  final anchorContext = anchorKey.currentContext;
  if (!context.mounted || anchorContext == null || !anchorContext.mounted) {
    return null;
  }
  final overlay = Navigator.maybeOf(context, rootNavigator: true)?.overlay;
  final target = overlay?.context.findRenderObject();
  final anchor = anchorContext.findRenderObject();
  if (anchor is! RenderBox ||
      target is! RenderBox ||
      !anchor.attached ||
      !target.attached ||
      !anchor.hasSize ||
      !target.hasSize ||
      anchor.size.isEmpty) {
    return null;
  }
  final rect = MatrixUtils.transformRect(
    anchor.getTransformTo(target),
    Offset.zero & anchor.size,
  );
  return _validOrigin(rect) ? rect : null;
}

bool _validOrigin(Rect? rect) => rect != null && rect.isFinite && !rect.isEmpty;

Color _barrierColor(BuildContext context, Color? explicit) =>
    explicit ??
    DialogTheme.of(context).barrierColor ??
    Theme.of(context).dialogTheme.barrierColor ??
    glassBarrierColor(context);

/// A native modal route whose page alone moves towards its final position.
class OriginDialogRoute<T> extends DialogRoute<T> {
  OriginDialogRoute({
    required super.context,
    required super.builder,
    Rect? origin,
    CapturedThemes? themes,
    Color? barrierColor,
    super.barrierDismissible = true,
    super.barrierLabel,
    super.settings,
    TraversalEdgeBehavior traversalEdgeBehavior =
        TraversalEdgeBehavior.closedLoop,
    super.requestFocus,
  }) : _origin = _validOrigin(origin) ? origin : null,
       _reducedMotion = reducedMotionOf(context),
       super(
         themes:
             themes ??
             InheritedTheme.capture(
               from: context,
               to: Navigator.of(context, rootNavigator: true).context,
             ),
         barrierColor: _barrierColor(context, barrierColor),
         traversalEdgeBehavior: traversalEdgeBehavior,
       );

  final Rect? _origin;
  final bool _reducedMotion;

  @override
  Duration get transitionDuration =>
      _reducedMotion ? Duration.zero : AppMotion.base;

  @override
  Duration get reverseTransitionDuration =>
      _reducedMotion ? Duration.zero : AppMotion.fast;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (_reducedMotion || reducedMotionOf(context)) return child;
    final viewport = MediaQuery.sizeOf(context);
    final center = viewport.center(Offset.zero);
    final delta = _origin == null ? Offset.zero : _origin.center - center;
    final travel = Offset(
      delta.dx.clamp(-AppSpace.xl, AppSpace.xl),
      delta.dy.clamp(-AppSpace.xl, AppSpace.xl),
    );
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final progress = AppMotion.ease.transform(animation.value);
        return Transform.translate(
          offset: travel * (1 - progress),
          child: Opacity(opacity: progress, child: child),
        );
      },
    );
  }
}

Future<T?> showOriginGlassPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Rect? origin,
  double maxWidth = 480,
  bool blurBackdrop = false,
  Color? barrierColor,
}) {
  return Navigator.of(context, rootNavigator: true).push<T>(
    OriginDialogRoute<T>(
      context: context,
      origin: origin,
      barrierColor: barrierColor,
      builder: (context) => _OriginPopover(
        origin: _validOrigin(origin) ? origin : null,
        maxWidth: maxWidth,
        blurBackdrop: blurBackdrop,
        child: Builder(builder: builder),
      ),
    ),
  );
}

class _OriginPopover extends StatelessWidget {
  const _OriginPopover({
    required this.origin,
    required this.maxWidth,
    required this.blurBackdrop,
    required this.child,
  });

  final Rect? origin;
  final double maxWidth;
  final bool blurBackdrop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // DialogRoute has already removed these safe-area paddings from its page.
    final rootMedia = MediaQuery.of(
      Navigator.of(context, rootNavigator: true).context,
    );
    final safe = rootMedia.padding;
    final insets = rootMedia.viewInsets;
    return LayoutBuilder(
      builder: (context, constraints) {
        final left = math.max(insets.left - safe.left, 0.0) + AppSpace.xl;
        final top = math.max(insets.top - safe.top, 0.0) + AppSpace.xl;
        final right = math.max(
          left,
          constraints.maxWidth -
              math.max(insets.right - safe.right, 0.0) -
              AppSpace.xl,
        );
        final bottom = math.max(
          top,
          constraints.maxHeight -
              math.max(insets.bottom - safe.bottom, 0.0) -
              AppSpace.xl,
        );
        final bounds = Rect.fromLTRB(left, top, right, bottom);
        final width = math.min(
          maxWidth.isFinite && maxWidth > 0 ? maxWidth : 480.0,
          bounds.width,
        );
        return MediaQuery.removeViewInsets(
          context: context,
          removeLeft: true,
          removeTop: true,
          removeRight: true,
          removeBottom: true,
          child: CustomSingleChildLayout(
            delegate: _PopoverPlacement(
              bounds: bounds,
              origin: origin?.shift(Offset(-safe.left, -safe.top)),
              width: width,
            ),
            // An unbounded outer height lets Dialog shrink-wrap its bounded
            // scroll viewport, keeping its Material hit region panel-sized.
            child: Dialog(
              backgroundColor: Colors.transparent,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              insetPadding: EdgeInsets.zero,
              insetAnimationDuration: Duration.zero,
              constraints: const BoxConstraints(),
              shape: const RoundedRectangleBorder(
                borderRadius: AppRadius.lgAll,
              ),
              child: GlassPane(
                blurBackdrop: blurBackdrop,
                child: Material(
                  type: MaterialType.transparency,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: bounds.height),
                    child: SingleChildScrollView(child: child),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PopoverPlacement extends SingleChildLayoutDelegate {
  const _PopoverPlacement({
    required this.bounds,
    required this.origin,
    required this.width,
  });

  final Rect bounds;
  final Rect? origin;
  final double width;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tightFor(width: width);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final anchor = origin;
    double x = bounds.center.dx - childSize.width / 2;
    double y = bounds.center.dy - childSize.height / 2;
    if (anchor != null) {
      x = anchor.left;
      final above = anchor.top - AppSpace.sm - childSize.height;
      final below = anchor.bottom + AppSpace.sm;
      final preferBelow = anchor.center.dy < bounds.center.dy;
      final fitsAbove = above >= bounds.top;
      final fitsBelow = below + childSize.height <= bounds.bottom;
      y = preferBelow
          ? (fitsBelow || !fitsAbove ? below : above)
          : (fitsAbove || !fitsBelow ? above : below);
    }
    return Offset(
      x.clamp(
        bounds.left,
        math.max(bounds.left, bounds.right - childSize.width),
      ),
      y.clamp(
        bounds.top,
        math.max(bounds.top, bounds.bottom - childSize.height),
      ),
    );
  }

  @override
  bool shouldRelayout(_PopoverPlacement oldDelegate) =>
      bounds != oldDelegate.bounds ||
      origin != oldDelegate.origin ||
      width != oldDelegate.width;
}
