import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'shell_dock.dart';
import 'tokens.dart';

/// A paint-only Dock overlay. The passive reveal sensor never joins hit testing.
class ShellDockAutoHide extends StatefulWidget {
  const ShellDockAutoHide({super.key, required this.child});

  final Widget child;

  @override
  State<ShellDockAutoHide> createState() => _ShellDockAutoHideState();
}

class _ShellDockAutoHideState extends State<ShellDockAutoHide>
    with SingleTickerProviderStateMixin {
  static const _initialDelay = Duration(seconds: 2);
  static const _leaveDelay = Duration(milliseconds: 800);
  static const _dwellDelay = Duration(milliseconds: 150);
  static const _revealMargin = 24.0;
  static const _edgeHeight = 24.0;

  final _boundsKey = GlobalKey();
  final _dockKey = GlobalKey();
  final _pointers = <int>{};
  late final _controller = AnimationController(
    vsync: this,
    duration: AppMotion.fast,
    value: 1,
  );
  late final _opacity = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.ease,
    reverseCurve: AppMotion.ease,
  );
  Timer? _hideTimer;
  Timer? _dwellTimer;
  bool _layoutPending = false;
  Offset? _mousePosition;
  bool _visible = true;
  bool _hovered = false;
  bool _focused = false;
  bool _inRegion = false;
  bool _covered = false;
  bool _accessible = false;
  bool _instant = false;
  bool _initialized = false;

  bool get _held =>
      _hovered ||
      _focused ||
      (_visible && _inRegion) ||
      _pointers.isNotEmpty ||
      _covered ||
      _accessible;

  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_trackEdge);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final accessible = MediaQuery.accessibleNavigationOf(context);
    final instant = MediaQuery.disableAnimationsOf(context);
    final covered = ModalRoute.isCurrentOf(context) == false;
    final changed = accessible != _accessible || covered != _covered;
    _accessible = accessible;
    _instant = instant;
    _covered = covered;
    if (_held) {
      _show(immediate: _covered || _accessible);
    } else if (!_initialized || changed) {
      _scheduleHide(_initialized ? _leaveDelay : _initialDelay);
    }
    if (_instant) _controller.value = _visible ? 1 : 0;
    _initialized = true;
    _afterLayout();
  }

  void _show({bool immediate = false}) {
    _cancelDwell();
    _hideTimer?.cancel();
    if (!_visible) setState(() => _visible = true);
    if (_instant || immediate) {
      _controller.value = 1;
    } else if (_controller.status != AnimationStatus.forward &&
        _controller.status != AnimationStatus.completed) {
      _controller.forward();
    }
  }

  void _scheduleHide(Duration delay) {
    _hideTimer?.cancel();
    if (_held) return;
    _hideTimer = Timer(delay, () {
      if (!mounted || _held) return;
      setState(() => _visible = false);
      if (_instant) {
        _controller.value = 0;
      } else {
        _controller.reverse();
      }
    });
  }

  void _trackEdge(PointerEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    if (event is! PointerHoverEvent &&
        event is! PointerMoveEvent &&
        event is! PointerAddedEvent &&
        event is! PointerRemovedEvent) {
      return;
    }
    _mousePosition = event is PointerRemovedEvent ? null : event.position;
    _updateEdge();
  }

  void _cancelDwell() {
    _dwellTimer?.cancel();
    _dwellTimer = null;
  }

  void _afterLayout() {
    if (_layoutPending) return;
    _layoutPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _layoutPending = false;
      if (mounted) {
        _updateEdge(
          dwellElapsed: _dwellTimer != null && !_dwellTimer!.isActive,
        );
      }
    });
  }

  void _updateEdge({bool dwellElapsed = false}) {
    final box = _boundsKey.currentContext?.findRenderObject() as RenderBox?;
    final dock = _dockKey.currentContext?.findRenderObject() as RenderBox?;
    final position = _mousePosition;
    var inside = false;
    var edge = false;
    if (position != null &&
        position.dx.isFinite &&
        position.dy.isFinite &&
        box != null &&
        box.attached &&
        box.hasSize &&
        dock != null &&
        dock.attached &&
        dock.hasSize &&
        box.size.isFinite &&
        dock.size.isFinite) {
      final point = box.globalToLocal(position);
      final topLeft = dock.localToGlobal(Offset.zero, ancestor: box);
      final bottomRight = dock.localToGlobal(
        dock.size.bottomRight(Offset.zero),
        ancestor: box,
      );
      final region = Rect.fromLTRB(
        (topLeft.dx - _revealMargin).clamp(0.0, box.size.width),
        topLeft.dy.clamp(0.0, box.size.height),
        (bottomRight.dx + _revealMargin).clamp(0.0, box.size.width),
        box.size.height,
      );
      inside = region.isFinite && region.contains(point);
      edge = inside && point.dy >= box.size.height - _edgeHeight;
    }
    final wasInside = _inRegion;
    _inRegion = inside;
    if (!inside) {
      _cancelDwell();
      if (wasInside) _scheduleHide(_leaveDelay);
    } else if (_visible || edge || dwellElapsed) {
      _show();
    } else {
      _dwellTimer ??= Timer(_dwellDelay, () {
        if (!mounted) return;
        _afterLayout();
        WidgetsBinding.instance.scheduleFrame();
      });
    }
  }

  void _hover(bool hovered) {
    _hovered = hovered;
    if (hovered) {
      _show();
    } else {
      _scheduleHide(_leaveDelay);
    }
  }

  void _focus(bool focused) {
    _focused = focused;
    if (focused) {
      _show();
    } else {
      _scheduleHide(_leaveDelay);
    }
  }

  void _release(PointerEvent event) {
    _pointers.remove(event.pointer);
    _scheduleHide(_leaveDelay);
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_trackEdge);
    _hideTimer?.cancel();
    _cancelDwell();
    _opacity.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _afterLayout();
        return SizedBox.expand(
          key: _boundsKey,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, kShellDockBottomGap),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Focus(
                canRequestFocus: false,
                onFocusChange: _focus,
                child: FadeTransition(
                  opacity: _opacity,
                  // Keep the original controls discoverable to Tab and assistive tech.
                  alwaysIncludeSemantics: true,
                  child: IgnorePointer(
                    ignoring: !_visible,
                    child: MouseRegion(
                      onEnter: (_) => _hover(true),
                      onExit: (_) => _hover(false),
                      child: Listener(
                        onPointerDown: (event) {
                          _pointers.add(event.pointer);
                          _show();
                        },
                        onPointerUp: _release,
                        onPointerCancel: _release,
                        onPointerSignal: (_) {
                          _show();
                          _scheduleHide(_leaveDelay);
                        },
                        onPointerPanZoomStart: (event) {
                          _pointers.add(event.pointer);
                          _show();
                        },
                        onPointerPanZoomEnd: _release,
                        child: _DockLayout(
                          key: _dockKey,
                          onLayout: _afterLayout,
                          child: widget.child,
                        ),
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
}

class _DockLayout extends SingleChildRenderObjectWidget {
  const _DockLayout({super.key, required this.onLayout, required super.child});

  final VoidCallback onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _DockLayoutBox(onLayout);

  @override
  void updateRenderObject(BuildContext context, _DockLayoutBox renderObject) {
    renderObject.onLayout = onLayout;
  }
}

class _DockLayoutBox extends RenderProxyBox {
  _DockLayoutBox(this.onLayout);

  VoidCallback onLayout;

  @override
  void performLayout() {
    super.performLayout();
    onLayout();
  }
}
