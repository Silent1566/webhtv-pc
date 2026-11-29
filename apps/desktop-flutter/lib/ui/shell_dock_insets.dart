import 'package:flutter/widgets.dart';

/// Scroll-tail clearance inherited only by shell page content.
class ShellDockInsets extends InheritedWidget {
  const ShellDockInsets({super.key, required this.bottom, required super.child})
    : assert(bottom >= 0 && bottom < double.infinity);

  final double bottom;

  static double bottomOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellDockInsets>()?.bottom ??
      0;

  @override
  bool updateShouldNotify(ShellDockInsets oldWidget) =>
      bottom != oldWidget.bottom;
}

double shellDockBottomInsetOf(BuildContext context) =>
    ShellDockInsets.bottomOf(context);
