part of 'companion_panel.dart';

/// Only the glass itself participates in hit testing. Never wrap the Stack
/// in a full-screen Material or gesture detector: the player lives under it.
class _RoomDock extends StatefulWidget {
  const _RoomDock({
    required this.burstSerial,
    required this.burstText,
    required this.spoilerGuard,
    required this.toggleGuard,
    required this.title,
    required this.status,
    required this.portrait,
    required this.onClose,
    required this.stop,
    required this.body,
  });
  final String title, status, burstText;
  final int burstSerial;
  final bool spoilerGuard;
  final VoidCallback? toggleGuard;
  final Widget portrait, body;
  final VoidCallback onClose;
  final VoidCallback? stop;

  @override
  State<_RoomDock> createState() => _RoomDockState();
}

class _RoomDockState extends State<_RoomDock>
    with SingleTickerProviderStateMixin {
  double _opacity = .80;
  double _width = 388;
  double? _right, _top;
  bool _collapsed = false;
  bool _float = false;
  String? _quote;
  late final _flight =
      AnimationController(
        vsync: this,
        duration: const Duration(seconds: 6),
        animationBehavior: AnimationBehavior.preserve,
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed) setState(() => _quote = null);
      });

  @override
  void didUpdateWidget(_RoomDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.stop == null) _float = false;
    final text = widget.burstText;
    if (!_float || text.isEmpty) {
      _clear();
      return;
    }
    // Only a completed role event changes this counter. Do not read the
    // stream, replay old events on opt-in, or project viewer comments.
    if (oldWidget.burstSerial == widget.burstSerial) return;
    if (text.length > 96 || text.contains(RegExp(r'[\r\n]|://'))) return;
    final clean = text.replaceAllMapped(_strong, (m) => m[1]!).trim();
    if (clean.isEmpty || clean.runes.length > 36) return;
    _quote = clean;
    _flight.forward(from: 0);
  }

  void _clear() {
    if (_quote == null) return;
    _quote = null;
    _flight.stop();
  }

  @override
  void dispose() {
    _flight.dispose();
    super.dispose();
  }

  Widget _burst(Size size) {
    final still = MediaQuery.disableAnimationsOf(context);
    final quote = Container(
      key: const Key('companion-burst'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xe5202243),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          widget.portrait,
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              _quote!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
    return Positioned(
      top: size.height * .12,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: still
            ? Center(child: quote)
            : AnimatedBuilder(
                animation: _flight,
                child: quote,
                builder: (context, child) => Align(
                  alignment: Alignment(1.45 - 2.9 * _flight.value, 0),
                  child: child,
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      if (size.isEmpty) return const SizedBox.shrink();
      final margin = size.width >= 520 ? 20.0 : 6.0;
      final maxWidth = min(560.0, max(0.0, size.width - 2 * margin));
      var width = min(_width, maxWidth);
      final height = min(760.0, size.height * (size.height < 540 ? .96 : .84));
      final room = Offset(size.width - width, size.height - height);
      var right = (_right ?? margin).clamp(0.0, room.dx);
      var top = (_top ?? min(56.0, room.dy * .45)).clamp(0.0, room.dy);
      void move(DragUpdateDetails d) => setState(() {
        _right = right = (right - d.delta.dx).clamp(0.0, room.dx);
        _top = top = (top + d.delta.dy).clamp(0.0, room.dy);
      });
      void resize(DragUpdateDetails d) => setState(() {
        _width = width = (width - d.delta.dx).clamp(
          292.0,
          max(292.0, min(maxWidth, size.width - right)),
        );
      });
      return Stack(
        children: [
          if (_quote != null) _burst(size),
          Positioned(
            key: const Key('companion-dock'),
            right: right,
            top: top,
            width: _collapsed ? min(width, 112.0) : width,
            height: _collapsed ? min(height, 52.0) : height,
            child: _collapsed
                ? _tab()
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SizedBox(
                      width: max(width, 288.0),
                      height: max(height, 270.0),
                      child: _glass(move, resize),
                    ),
                  ),
          ),
        ],
      );
    },
  );

  Widget _tab() => Material(
    color: const Color(0xe0191c39),
    shape: const StadiumBorder(side: BorderSide(color: Color(0x40ffffff))),
    clipBehavior: Clip.antiAlias,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: '展开影伴',
            child: InkWell(
              onTap: () => setState(() => _collapsed = false),
              child: Row(
                children: [
                  const Icon(Icons.chevron_left, size: 20),
                  widget.portrait,
                ],
              ),
            ),
          ),
          _close(),
        ],
      ),
    ),
  );

  Widget _close() => IconButton(
    tooltip: '关闭影伴',
    icon: const Icon(Icons.close_rounded, size: 20),
    onPressed: widget.onClose,
  );

  Widget _glass(
    GestureDragUpdateCallback move,
    GestureDragUpdateCallback resize,
  ) {
    // Tint the backing only, never composite the player or messages with Opacity.
    return DecoratedBox(
      key: const Key('companion-glass'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            const Color(0xff26294e).withValues(alpha: _opacity),
            const Color(0xff0c1028).withValues(alpha: _opacity),
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0x42e8eaff)),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            Column(
              children: [
                _header(move),
                _controls(),
                const Divider(color: Color(0x2ee2deff), height: 1),
                Expanded(child: widget.body),
              ],
            ),
            Positioned(
              top: 62,
              left: 0,
              bottom: 16,
              width: 12,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeLeftRight,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: resize,
                  child: Center(
                    child: Container(
                      width: 3,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.white38,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(GestureDragUpdateCallback move) => MouseRegion(
    cursor: SystemMouseCursors.move,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: move,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 5, 2),
        child: Row(
          children: [
            widget.portrait,
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (widget.status.isNotEmpty)
                    Text(
                      widget.status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xff89ebcf),
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
            ),
            if (widget.stop != null)
              TextButton(
                onPressed: widget.stop,
                child: const Text(
                  '结束陪看',
                  style: TextStyle(color: Color(0xffffc0ba), fontSize: 12),
                ),
              ),
            IconButton(
              tooltip: '收起影伴',
              icon: const Icon(Icons.remove_rounded, size: 20),
              onPressed: () => setState(() => _collapsed = true),
            ),
            _close(),
          ],
        ),
      ),
    ),
  );

  Widget _toggle(String label, String hint, bool value, VoidCallback? toggle) =>
      Tooltip(
        message: hint,
        child: Semantics(
          toggled: value,
          child: TextButton(
            onPressed: toggle,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              foregroundColor: value
                  ? const Color(0xff8ef5d7)
                  : const Color(0xffd6dbfc),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(value ? Icons.toggle_on_rounded : Icons.toggle_off_outlined, size: 24),
                const SizedBox(width: 4),
                Text(label, style: const TextStyle(fontSize: 12)),
              ],
            ),
          ),
        ),
      );

  Widget _controls() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 300 || MediaQuery.textScalerOf(context).scale(12) > 15;
        return Row(
          children: [
            if (!compact)
              const Text(
                '背景',
                style: TextStyle(color: Color(0xffdee1ff), fontSize: 12),
              ),
            Expanded(
              child: Slider(
                value: _opacity,
                min: .60,
                max: 1,
                divisions: 20,
                activeColor: const Color(0xffc2baff),
                inactiveColor: Colors.white24,
                semanticFormatterCallback: (v) => '背景不透明度 ${(100 * v).round()}%',
                onChanged: (v) => setState(() => _opacity = v),
              ),
            ),
            if (!compact)
              Text(
                '${(_opacity * 100).round()}%',
                style: const TextStyle(color: Color(0xffdee1ff), fontSize: 12),
              ),
            if (widget.stop != null)
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: constraints.maxWidth * .65),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _toggle(
                        '防剧透',
                        '按作品记住防剧透设置，切换时会清空当前对话',
                        widget.spoilerGuard,
                        widget.toggleGuard,
                      ),
                      _toggle('短句飘字', '仅本机可见，不会发到公共弹幕', _float, () {
                        setState(() {
                          _float = !_float;
                          if (!_float) _clear();
                        });
                      }),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}
