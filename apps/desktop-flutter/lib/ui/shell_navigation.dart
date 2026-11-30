import 'dart:async';

import 'package:flutter/material.dart';

import 'shell_dock.dart';
import 'shell_dock_auto_hide.dart';

class ShellNavigationHost extends StatefulWidget {
  const ShellNavigationHost({super.key, required this.child});

  final Widget child;

  @override
  State<ShellNavigationHost> createState() => _ShellNavigationHostState();
}

class _ShellNavigationHostState extends State<ShellNavigationHost> {
  final _session = _NavigationSession();

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _NavigationScope(session: _session, child: widget.child);
}

class _NavigationScope extends InheritedNotifier<_NavigationSession> {
  const _NavigationScope({
    required _NavigationSession session,
    required super.child,
  }) : super(notifier: session);

  static _NavigationSession? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_NavigationScope>()?.notifier;
}

class _NavigationSession extends ChangeNotifier {
  _ShellNavigationBindingState? owner;
  bool _disposed = false;
  bool _notificationPending = false;

  _ShellNavigationBindingState? get activeOwner {
    final binding = owner;
    return !_disposed &&
            binding != null &&
            binding.mounted &&
            binding._route?.isActive == true &&
            binding._navigator?.mounted == true
        ? binding
        : null;
  }

  void changed() {
    if (_disposed || _notificationPending) return;
    _notificationPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notificationPending = false;
      if (!_disposed) notifyListeners();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void attach(_ShellNavigationBindingState binding) {
    if (_disposed || identical(owner, binding)) return;
    owner = binding;
    changed();
  }

  void detach(_ShellNavigationBindingState binding) {
    if (!identical(owner, binding)) return;
    owner = null;
    changed();
  }

  @override
  void dispose() {
    _disposed = true;
    owner = null;
    super.dispose();
  }
}

class ShellNavigationBinding extends StatefulWidget {
  const ShellNavigationBinding({
    super.key,
    required this.selectedIndex,
    required this.updateCount,
    required this.onDestinationSelected,
    required this.onReturnToRoot,
    required this.child,
  });

  final int selectedIndex, updateCount;
  final ValueChanged<int> onDestinationSelected;
  final VoidCallback onReturnToRoot;
  final Widget child;

  @override
  State<ShellNavigationBinding> createState() => _ShellNavigationBindingState();
}

class _NavigationAnchor {
  const _NavigationAnchor(this.navigator, this.route);

  final NavigatorState navigator;
  final ModalRoute<dynamic> route;

  bool get active => navigator.mounted && route.isActive;
}

class _ShellNavigationBindingState extends State<ShellNavigationBinding> {
  _NavigationSession? _session;
  ModalRoute<dynamic>? _route;
  NavigatorState? _navigator;
  List<_NavigationAnchor> _anchors = const [];
  bool _selecting = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final session = _NavigationScope.of(context);
    _route = ModalRoute.of(context);
    _navigator = Navigator.maybeOf(context);
    final anchors = <_NavigationAnchor>[];
    var cursor = context;
    final visited = <NavigatorState>{};
    while (true) {
      final route = ModalRoute.of(cursor);
      final navigator = route?.navigator;
      if (navigator == null || route == null || !visited.add(navigator)) break;
      anchors.add(_NavigationAnchor(navigator, route));
      cursor = navigator.context;
    }
    _anchors = anchors;
    if (!identical(_session, session)) {
      _session?.detach(this);
      _session = session;
    }
    session?.attach(this);
  }

  @override
  void didUpdateWidget(ShellNavigationBinding oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.updateCount != widget.updateCount) {
      _session?.changed();
    }
  }

  bool get _active =>
      mounted && (_session == null || identical(_session!.activeOwner, this));

  Route<dynamic>? _topRoute(NavigatorState navigator) {
    Route<dynamic>? top;
    navigator.popUntil((route) {
      top = route;
      return true;
    });
    return top;
  }

  Future<void> _select(int index, ModalRoute<dynamic>? origin) async {
    if (!_active || _selecting || origin?.isCurrent == false) return;
    final anchors = _anchors;
    final originIndex = anchors.indexWhere(
      (anchor) => identical(anchor.navigator, origin?.navigator),
    );
    bool active() =>
        _active &&
        anchors.isNotEmpty &&
        identical(_route, anchors.first.route) &&
        anchors.every((anchor) => anchor.active);
    if (!active() ||
        originIndex < 0 ||
        anchors
            .skip(originIndex + 1)
            .any((anchor) => !anchor.route.isCurrent)) {
      return;
    }
    _selecting = true;
    try {
      final returning = anchors.any((anchor) => !anchor.route.isCurrent);
      if (returning) {
        // Ancestor routes can cover a nested shell (episode details deliberately
        // use rootNavigator). Reveal each containing route before its child root.
        for (final anchor in anchors.reversed) {
          final visited = <Route<dynamic>>{};
          while (active() && !anchor.route.isCurrent) {
            final top = _topRoute(anchor.navigator);
            if (top == null || !visited.add(top)) return;
            await anchor.navigator.maybePop();
            if (!active() || top.isActive) return;
          }
        }
        if (!active() || anchors.any((anchor) => !anchor.route.isCurrent)) {
          return;
        }
        widget.onReturnToRoot();
      }
      if (active() && anchors.every((anchor) => anchor.route.isCurrent)) {
        widget.onDestinationSelected(index);
      }
    } finally {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _selecting = false;
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  @override
  void dispose() {
    _session?.detach(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _LocalBindingScope(
    binding: this,
    selectedIndex: widget.selectedIndex,
    updateCount: widget.updateCount,
    child: widget.child,
  );
}

class _LocalBindingScope extends InheritedWidget {
  const _LocalBindingScope({
    required this.binding,
    required this.selectedIndex,
    required this.updateCount,
    required super.child,
  });

  final _ShellNavigationBindingState binding;
  final int selectedIndex, updateCount;

  static _ShellNavigationBindingState? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LocalBindingScope>()?.binding;

  @override
  bool updateShouldNotify(_LocalBindingScope oldWidget) =>
      binding != oldWidget.binding ||
      selectedIndex != oldWidget.selectedIndex ||
      updateCount != oldWidget.updateCount;
}

class ShellNavigationDock extends StatelessWidget {
  const ShellNavigationDock({super.key});

  @override
  Widget build(BuildContext context) {
    final session = _NavigationScope.of(context);
    final binding = session == null
        ? _LocalBindingScope.of(context)
        : session.activeOwner;
    final route = ModalRoute.of(context);
    if (binding == null || !binding._active) {
      return const SizedBox.shrink();
    }
    return ShellDockAutoHide(
      child: ShellDock(
        selectedIndex: binding.widget.selectedIndex,
        updateCount: binding.widget.updateCount,
        onDestinationSelected: (index) =>
            unawaited(binding._select(index, route)),
      ),
    );
  }
}

class ShellNavigationPage extends StatelessWidget {
  const ShellNavigationPage({super.key, required this.child});

  final Widget child;

  static double bottomInsetOf(BuildContext context) =>
      _NavigationScope.of(context)?.activeOwner == null
      ? 0
      : kShellDockContentClearance;

  @override
  Widget build(BuildContext context) {
    if (bottomInsetOf(context) == 0) return child;
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        const Positioned.fill(child: ShellNavigationDock()),
      ],
    );
  }
}
