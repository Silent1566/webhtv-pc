part of 'companion_panel.dart';

final _strong = RegExp(r'\*\*([^*\r\n]+)\*\*');

// Treat all other markup, including image and URL syntax, as inert text.
TextSpan _emphasis(String text, Color tint) {
  final spans = <TextSpan>[];
  var cursor = 0;
  for (final match in _strong.allMatches(text)) {
    spans.add(TextSpan(text: text.substring(cursor, match.start)));
    spans.add(
      TextSpan(
        text: match.group(1),
        style: TextStyle(color: tint, fontWeight: FontWeight.w700),
      ),
    );
    cursor = match.end;
  }
  return TextSpan(
    children: [
      ...spans,
      TextSpan(text: text.substring(cursor)),
    ],
  );
}

class _ChatFeed extends StatefulWidget {
  const _ChatFeed(this.session, this.actor, this.suggestion, {required this.onQuote});
  final ValueChanged<String> onQuote;
  final CompanionSession session;
  final Persona? actor;
  final Widget? suggestion;

  @override
  State<_ChatFeed> createState() => _ChatFeedState();
}

class _ChatFeedState extends State<_ChatFeed> {
  final _scroll = ScrollController();
  bool _follow = true;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _latest() {
    if (_scroll.hasClients && _scroll.position.extentAfter > 0) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    // Forward layout keeps older rows stationary as the last message grows.
    // The session bounds the message list, so the bottom is exact in one pass.
    if (_follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _follow) _latest();
      });
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<ScrollUpdateNotification>(
          onNotification: (event) {
            final nearEnd = event.metrics.extentAfter < 20;
            if (event.depth == 0 && nearEnd != _follow) {
              setState(() => _follow = nearEnd);
            }
            return false;
          },
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
            child: SelectionArea(
              child: Column(
                children: [
                  if (s.messages.isNotEmpty) ...[
                    for (final m in s.messages)
                      _bubble(
                        m.text,
                        mine: m.mine,
                        live: m.live,
                        quoteId: m.mine ? null : m.id,
                        mood: !s.busy && m == s.messages.last
                            ? s.emotion : 'neutral',
                      ),
                    if (s.busy)
                      _bubble(
                        s.messages.last.mine && s.reply.isNotEmpty
                            ? s.reply : '正在想…',
                        mood: _mood(s),
                      ),
                  ] else ...[
                    for (final turn in s.history) ...[
                      _bubble(turn.question, mine: true),
                      _bubble(turn.reply),
                    ],
                    if (s.question.isNotEmpty) _bubble(s.question, mine: true),
                    if (s.reply.isNotEmpty)
                      _bubble(s.reply, mood: _mood(s))
                    else if (s.busy)
                      _bubble('正在想…', mood: _mood(s)),
                    if (s.reaction.isNotEmpty)
                      _bubble(s.reaction, live: true, mood: s.emotion),
                  ],
                  if (widget.suggestion != null) widget.suggestion!,
                  if (s.visionNotice.isNotEmpty || s.frameUnavailable)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          s.visionNotice.isNotEmpty
                              ? s.visionNotice
                              : '暂时无法取到视频画面，仍可用进度和已播字幕聊天。',
                          style: const TextStyle(
                            color: Color(0xffdadbf8),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  if (s.error != null)
                    Text(
                      s.error!,
                      style: const TextStyle(color: Color(0xffffb8b4)),
                    ),
                  if (!s.connected)
                    const Text('正在同步播放位置…')
                  else if (s.messages.isEmpty &&
                      s.history.isEmpty &&
                      s.reply.isEmpty &&
                      s.question.isEmpty &&
                      s.reaction.isEmpty &&
                      !s.busy &&
                      s.suggestion == null)
                    _bubble('一起看吧，想聊哪段剧情？'),
                ],
              ),
            ),
          ),
        ),
        if (!_follow)
          Positioned(
            bottom: 6,
            right: 14,
            child: IconButton.filledTonal(
              tooltip: '回到最新消息',
              onPressed: _latest,
              icon: const Icon(Icons.arrow_downward_rounded),
            ),
          ),
      ],
    );
  }

  Widget _bubble(
    String text, {
    bool mine = false,
    bool live = false,
    String? quoteId,
    String mood = 'neutral',
  }) {
    final accent = mine
        ? const Color(0xffc4ccff)
        : live
        ? const Color(0xff90f4d6)
        : _accent(widget.actor);
    final name = mine ? '我' : widget.actor?.name ?? '影伴';
    const round = Radius.circular(13);
    const notch = Radius.circular(3);
    return Padding(
      padding: const EdgeInsets.only(bottom: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: mine
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        children: [
          if (!mine) ...[
            _Portrait(widget.actor, mood: mood),
            const SizedBox(width: 8),
          ] else
            const SizedBox(width: 40),
          Flexible(
            child: Column(
              crossAxisAlignment: mine
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        live ? '$name · 即时反应' : name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: accent,
                        ),
                      ),
                    ),
                    if (quoteId != null)
                      SizedBox(
                        width: 36,
                        height: 24,
                        child: IconButton(
                          tooltip: '引用',
                          padding: EdgeInsets.zero,
                          color: const Color(0xffd6dbfc),
                          onPressed: widget.session.busy
                              ? null
                              : () => widget.onQuote(quoteId),
                          icon: const Icon(Icons.reply_rounded, size: 17),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.only(
                      topLeft: mine ? round : notch,
                      topRight: mine ? notch : round,
                      bottomLeft: round,
                      bottomRight: round,
                    ),
                    color: mine
                        ? const Color(0xcc4a498f)
                        : live
                        ? const Color(0xcc165055)
                        : const Color(0xc529304f),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Text.rich(
                      _emphasis(text, accent),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        height: 1.48,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
