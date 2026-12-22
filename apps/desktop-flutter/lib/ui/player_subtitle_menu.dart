// 字幕菜单（轨选择弹层 / 搜索 / 本地文件 / 失败提示 / 样式弹层）与字幕样式档位表。
//
// 为什么是 `part`：这些入口全部依赖页面实时状态（`_controller` 的轨道与当前
// 选择、`_subtitleStyle`、`_mediaGeneration` 的换代闸门、`setState` / toast），
// 抽成独立 widget 得先把状态做成快照；本轮只搬不改，语义保持逐字一致。
// 档位表 `subtitleColorChoices` 留在同一 library 内，弹层与右键菜单仍共用一张表。
part of 'player_page.dart';

/// 偏移菜单的一步：0.1 秒（内部一律毫秒，见 `TrackOffset`）。
///
/// 只在这一层用：界面不换算成 mpv 的秒，换算的唯一出口是
/// `mpv_properties.dart` 的 `mpvSecondsFromMilliseconds`。
const int _trackOffsetStepMs = 100;

/// 字幕文字色的可选档位（底部弹层与右键菜单共用同一张表）。
///
/// 两处必须同源：菜单里的选中判定比对的是 `textColorValue`，各写一张表会
/// 出现「菜单里选了黄、弹层里不显示选中」这类割裂。
const List<({String label, int value})> subtitleColorChoices = [
  (label: '白', value: 0xFFFFFFFF),
  (label: '黄', value: 0xFFFFEB3B),
  (label: '青', value: 0xFF18FFFF),
  (label: '绿', value: 0xFFB2FF59),
  (label: '橙', value: 0xFFFFAB40),
  (label: '粉', value: 0xFFFF4081),
];

/// 内嵌字幕轨在菜单 id 里的前缀（`core/subtitle.dart` 的
/// `embeddedSubtitleOptions` 就是这么拼的）：次字幕写的是 mpv 轨道号，
/// 这层前缀必须剥掉，否则 `embedded:1` 会被白名单直接拒。
const String _embeddedSubtitleIdPrefix = 'embedded:';

/// 主字幕的**引擎轨道 id**：次字幕候选的剔除对象，也是同轨回落的比对对象。
///
/// 两个来源都必需：内嵌轨的菜单 id 是 `embedded:<trackId>`，剥掉前缀就是 mpv
/// 认得的轨道号；外挂/本地字幕由控制器自己登记（菜单 id 是 `external:0`、临时
/// 文件路径，不是轨道号），只有引擎此刻上报的主字幕才是。未选/关闭时引擎给的
/// 是 `auto`/`no` 这类伪轨，统一成空串（＝ 没有主字幕要剔除）。
String _primarySubtitleTrackId(PlayerController controller) {
  return controller.primarySubtitleTrackId;
}

bool _isSelectedMainSubtitle(
  PlayerController controller,
  SubtitleOption option,
) {
  final selected = controller.selectedSubtitle;
  if (selected == null) return false;
  if (option.id == SubtitleOption.offId) {
    return selected.id == SubtitleOption.offId;
  }
  if (option.isExternal && selected.isExternal) {
    final optionUrl = option.url?.trim() ?? '';
    final selectedUrl = selected.url?.trim() ?? '';
    if (optionUrl.isNotEmpty && selectedUrl.isNotEmpty) {
      return optionUrl == selectedUrl;
    }
  }
  return selected.kind == option.kind && selected.id == option.id;
}

String _subtitleSourceLabel(SubtitleOption option) {
  final explicit = option.sourceLabel.trim();
  if (explicit.isNotEmpty) return explicit;
  final provider = option.providerId.trim();
  if (provider.isNotEmpty) {
    return provider == 'local' ? '本地文件' : subtitleProviderLabel(provider);
  }
  return option.isExternal ? '外挂' : '内嵌';
}

String? _mainSubtitleMeta(PlayerController controller, SubtitleOption option) {
  if (option.id == SubtitleOption.offId) return null;
  final parts = <String>[_subtitleSourceLabel(option)];
  final format = option.format.trim();
  if (option.isExternal && format.isNotEmpty) {
    parts.add(format.toUpperCase());
  }
  final language = option.language.trim();
  if (language.isNotEmpty && !option.label.contains(language)) {
    parts.add(language);
  }
  final secondaryId = controller.secondarySubtitleId;
  if (option.isExternal) {
    final trackId = controller.loadedExternalTrackIdFor(option.url);
    if (trackId != null && trackId == secondaryId) {
      parts.add('当前次字幕');
    } else if (trackId != null && controller.supportsSecondarySubtitle) {
      parts.add('已加载');
    }
  } else if (option.id.startsWith(_embeddedSubtitleIdPrefix)) {
    final embeddedId = option.id.substring(_embeddedSubtitleIdPrefix.length);
    if (embeddedId.isNotEmpty && embeddedId == secondaryId) {
      parts.add('当前次字幕');
    }
  }
  return parts.join(' · ');
}

String? _secondarySubtitleMeta(
  PlayerController controller,
  PlayerTrackOption option,
) {
  if (option.isOff) return null;
  final external = controller.externalSubtitleForTrackId(option.id);
  if (external != null) {
    final parts = <String>[_subtitleSourceLabel(external)];
    final format = external.format.trim();
    if (format.isNotEmpty) parts.add(format.toUpperCase());
    parts.add('与主字幕同时显示');
    return parts.join(' · ');
  }
  return '内嵌 · 与主字幕同时显示';
}

extension _PlayerPageSubtitleMenu on _PlayerPageState {
  /// 手动搜索字幕：打开搜索窗口 → 选中 → 下载/套用 → 记忆。
  ///
  /// 窗口只负责交互（可离屏测试）；搜索、下载、套用、记忆都在这一侧。
  Future<void> _showSubtitleSearch() async {
    final settings = widget.state.subtitleSettings;
    if (!settings.hasAnyProvider) {
      _showPlayerMessage(
        '未配置字幕源：请先在 设置 → 字幕源 填写 ASSRT / 迅雷 / 射手或本地目录',
        kind: ToastKind.error,
      );
      return;
    }
    final generation = _mediaGeneration;
    final service = _subtitleService(timeout: const Duration(seconds: 15));
    final selected = await showSubtitleSearchDialog(
      blurBackdrop: false,
      context: context,
      initialQuery: _subtitleQuery(),
      search: (query) => service.searchReport(query: query, settings: settings),
      preferredLanguages: settings.preferredLanguages,
      pickLocalFile: _pickLocalSubtitleFile,
    );
    if (selected == null || !mounted || generation != _mediaGeneration) return;
    final applied = await _applySubtitleCandidate(selected, remember: true);
    // 只有从字幕源搜到的候选才值得学标题：本地文件名不是影片名。
    if (applied && selected.providerId != 'local') {
      await widget.state.learnBusinessTitle(
        rawTitle: _request.vodName,
        confirmedTitle: selected.title,
        siteKey: _request.siteKey,
        vodId: _request.vodId,
      );
    }
  }

  /// 搜索窗口里的「选择本地文件…」：原生文件对话框，取消返回 null。
  Future<String?> _pickLocalSubtitleFile() async {
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择字幕文件',
        type: FileType.custom,
        allowedExtensions: const ['srt', 'ass', 'ssa', 'vtt', 'sub'],
      );
      return file?.path;
    } catch (error) {
      widget.state.log.warning('选择本地字幕文件失败 $error', scope: 'subtitle');
      return null;
    }
  }

  /// 选择本地字幕文件：路径输入 → 加载并记忆。
  Future<void> _showLocalSubtitlePicker() async {
    var input = '';
    final path = await showDialog<String>(
      context: context,
      builder: (context) => GlassAlertDialog(
        blurBackdrop: false,
        title: const Text('本地字幕文件'),
        content: TextField(
          onChanged: (value) => input = value,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: r'C:\subtitles\movie.srt',
          ),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(input),
            child: const Text('加载'),
          ),
        ],
      ),
    );
    final trimmed = path?.trim() ?? '';
    if (trimmed.isEmpty || !mounted) return;
    final candidate = SubtitleCandidate(
      providerId: 'local',
      assetId: trimmed,
      title: trimmed.split(Platform.pathSeparator).last,
      language: '',
      format: '',
      url: trimmed,
    );
    await _applySubtitleCandidate(candidate, remember: true);
  }

  /// 字幕失败提示：不阻断播放，只用浮动提示告知（§10.4）。
  void _showSubtitleError(String message) {
    if (!mounted || _lastShownSubtitleError == message) return;
    _lastShownSubtitleError = message;
    // 不传 duration：走 error 默认的 15s，`字幕设置` 动作在这段时间内都可点。
    // 去重闸门 [_lastShownSubtitleError] 必须保留：同一条失败只提示一次。
    showToast(
      message,
      kind: ToastKind.error,
      action: AppToastAction(label: '字幕设置', onPressed: _showSubtitleMenu),
    );
  }

  Future<void> _showSubtitleMenu({bool fromButton = false}) async {
    if (_subtitleMenuOpen) return;
    final origin = fromButton
        ? panelOriginRect(context, _subtitleMenuAnchor)
        : null;
    if (fromButton) _subtitleMenuFocus.requestFocus();
    _subtitleMenuOpen = true;
    final options = _controller.subtitleOptions;
    // 次字幕的入口与候选都在 core 里判（[canOfferSecondarySubtitle] 要求至少
    // 两条真实字幕轨）：界面只把「引擎报了哪些字幕轨」「主字幕是哪一条」递进去，
    // 不自己数轨、也不自己判同轨——判两处迟早出现「界面开着、内核写的是 no」。
    final primaryId = _primarySubtitleTrackId(_controller);
    final rawSubtitleTracks = _controller.rawSubtitleTrackInfos;
    final supportsSecondary = _controller.supportsSecondarySubtitle;
    final activeTrackCount = options
        .where((option) => option.id != SubtitleOption.offId)
        .length;
    final externalTrackCount = options
        .where((option) => option.isExternal)
        .length;
    final embeddedTrackCount = activeTrackCount - externalTrackCount;
    final showSecondary =
        supportsSecondary &&
        canOfferSecondarySubtitle(
          tracks: rawSubtitleTracks,
          primaryId: primaryId,
        );
    final secondaryOptions = showSecondary
        ? buildSecondarySubtitleOptions(
            tracks: rawSubtitleTracks,
            selectedId: _controller.secondarySubtitleId,
            excludeId: primaryId,
          )
        : const <PlayerTrackOption>[];
    final summaryText = activeTrackCount == 0
        ? '暂无字幕轨'
        : externalTrackCount > 0 && embeddedTrackCount > 0
        ? '共 $activeTrackCount 条（外挂 $externalTrackCount · 内嵌 $embeddedTrackCount）'
        : externalTrackCount > 0
        ? '共 $activeTrackCount 条（外挂 $externalTrackCount）'
        : '共 $activeTrackCount 条（内嵌 $embeddedTrackCount）';
    ModalRoute<Object?>? menuRoute;
    Widget content(BuildContext context) {
      menuRoute = ModalRoute.of<Object?>(context);
      final theme = Theme.of(context);
      final muted = theme.colorScheme.onSurfaceVariant;
      final accent = theme.colorScheme.primary;
      return SafeArea(
        child: ListView(
          shrinkWrap: true,
          physics: origin == null ? null : const NeverScrollableScrollPhysics(),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpace.lg,
                AppSpace.md,
                AppSpace.lg,
                AppSpace.sm,
              ),
              child: Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.md,
                        vertical: AppSpace.xs,
                      ),
                    ),
                    icon: const Icon(Icons.search, size: 16),
                    label: const Text('搜索字幕…'),
                    onPressed: () => Navigator.of(context).pop('search'),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.md,
                        vertical: AppSpace.xs,
                      ),
                    ),
                    icon: const Icon(Icons.folder_open_outlined, size: 16),
                    label: const Text('选择本地字幕文件…'),
                    onPressed: () => Navigator.of(context).pop('local'),
                  ),
                  if (_subtitleTools.available(_controller)) ...[
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: const Icon(Icons.subtitles_outlined, size: 16),
                      label: const Text('字幕内容'),
                      onPressed: () => Navigator.of(context).pop('content'),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: const Icon(Icons.translate, size: 16),
                      label: const Text('翻译字幕'),
                      onPressed: () => Navigator.of(context).pop('translate'),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpace.lg,
                AppSpace.md,
                AppSpace.lg,
                AppSpace.xs,
              ),
              child: Row(
                children: [
                  Text(
                    '主字幕',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Text(
                      summaryText,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: muted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            for (final option in options)
              Builder(
                builder: (context) {
                  final isSelected = _isSelectedMainSubtitle(
                    _controller,
                    option,
                  );
                  final meta = _mainSubtitleMeta(_controller, option);
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: AppSpace.lg,
                    ),
                    selected: isSelected,
                    selectedTileColor: accent.withValues(alpha: 0.10),
                    leading: Icon(
                      option.id == SubtitleOption.offId
                          ? Icons.subtitles_off_outlined
                          : (option.isExternal
                                ? Icons.description_outlined
                                : Icons.subtitles_outlined),
                      size: 20,
                      color: isSelected ? accent : muted,
                    ),
                    title: Text(
                      option.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: meta == null
                        ? null
                        : Text(
                            meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: muted,
                            ),
                          ),
                    trailing: isSelected
                        ? Icon(Icons.check, size: 18, color: accent)
                        : null,
                    onTap: () => Navigator.of(context).pop(option),
                  );
                },
              ),
            if (options.isEmpty)
              const ListTile(
                title: Text('当前视频没有字幕轨'),
                subtitle: Text('可以搜索字幕或选择本地文件'),
              ),
            // 只有一条字幕轨时这一整组不出现：次字幕天生是「第二条」，主字幕
            // 占掉唯一那条后候选为空，做出来就是个点不出东西的死入口。
            if (showSecondary)
              ..._secondarySubtitleTiles(context, secondaryOptions),
            if (supportsSecondary && !showSecondary && activeTrackCount >= 2)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.lg,
                  AppSpace.xs,
                  AppSpace.lg,
                  AppSpace.sm,
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, size: 16, color: muted),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Text(
                        '加载两条及以上字幕后可启用双字幕',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (!supportsSecondary &&
                (activeTrackCount >= 2 || rawSubtitleTracks.length >= 2)) ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.lg,
                  AppSpace.sm,
                  AppSpace.lg,
                  AppSpace.sm,
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, size: 16, color: muted),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Text(
                        '次字幕仅支持 MPV 内核，当前内核仅支持单字幕',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const Divider(height: 1),
            // 偏移这两组就地刷新：页面的 setState 到不了这个弹层，而当前值
            // 读的是页面字段 `_options`（`_livePatchOptions` 会同步更新它），
            // 所以这里只需要一个「只重建本块」的刷新入口。
            StatefulBuilder(
              builder: (context, setSheetState) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _trackOffsetTile(
                    TrackOffsetKind.subtitle,
                    onChanged: () => setSheetState(() {}),
                  ),
                  _trackOffsetTile(
                    TrackOffsetKind.audio,
                    onChanged: () => setSheetState(() {}),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    Object? selected;
    try {
      selected = origin == null
          ? await showPlayerGlassSheet<Object>(
              context: context,
              builder: content,
            )
          : await showOriginGlassPanel<Object>(
              context: context,
              origin: origin,
              blurBackdrop: false,
              builder: content,
            );
    } finally {
      void releaseMenu() {
        _subtitleMenuOpen = false;
        if (mounted &&
            fromButton &&
            selected != 'search' &&
            selected != 'local' &&
            selected != 'content' &&
            selected != 'translate' &&
            (ModalRoute.of(context)?.isCurrent ?? false)) {
          _touchControls();
          _subtitleMenuFocus.requestFocus();
        }
      }

      final route = menuRoute;
      if (route == null) {
        releaseMenu();
      } else {
        unawaited(route.completed.whenComplete(releaseMenu));
      }
    }
    if (selected == null || !mounted) return;
    if (selected == 'content' || selected == 'translate') {
      await _subtitleTools.show(
        context,
        translate: selected == 'translate',
        state: widget.state,
        player: _controller,
        position: _danmakuPositionNotifier,
        offsetMs: _subtitleDelayMs,
        onSeek: (position) => unawaited(_seekFromUser(position)),
        onError: (error) => _showPlayerMessage(error, kind: ToastKind.error),
      );
      return;
    }
    if (selected == 'search') {
      await _showSubtitleSearch();
      return;
    }
    if (selected == 'local') {
      await _showLocalSubtitlePicker();
      return;
    }
    // 次字幕那一组回传的是引擎轨道号（`PlayerTrackOption`），走另一条落盘口径：
    // 主字幕是「一条」，次字幕是「一套与主字幕并联的选择」，两者写的是不同的
    // mpv 属性（`sid` vs `secondary-sid`），不能混在同一个分支里。
    if (selected is PlayerTrackOption &&
        selected.kind == PlayerTrackKind.secondarySubtitle) {
      await _selectSecondarySubtitle(selected.id);
      return;
    }
    if (selected is! SubtitleOption) return;
    _controller.clearSubtitleError();
    final ok = await _controller.selectSubtitle(
      selected,
      headers: _request.subtitleHeaders,
    );
    final error = _controller.subtitleError;
    if (ok) {
      widget.state.log.info(
        '字幕已切换 sub=${selected.label} kind=${selected.kind.name}',
        scope: 'subtitle',
      );
      // 只记内嵌轨：外挂/本地/网络字幕随集变化，由 `SubtitleMatchRecord` 另管。
      if (!selected.isExternal && selected.id != SubtitleOption.offId) {
        _rememberTrackChoice(PlayerTrackSlot.subtitle, selected.id);
      }
      return;
    }
    widget.state.log.warning(
      '字幕切换失败 sub=${selected.label} ${error ?? "未知错误"}',
      scope: 'subtitle',
    );
    if (error != null) _showSubtitleError(error);
  }

  /// 「次字幕」这一组：标题 + 「关闭」+ 除主字幕之外的每条字幕轨。
  ///
  /// 只在 [canOfferSecondarySubtitle] 为真时被调用（见 [_showSubtitleMenu]）。
  /// 选中态不在这里算：`option.selected` 来自 [buildSecondarySubtitleOptions]，
  /// 它读的就是落盘值 [_options]，界面只是照抄——两处各判一次，就会出现菜单里
  /// 打勾的那条和写进内核的那条不是同一条。
  List<Widget> _secondarySubtitleTiles(
    BuildContext context,
    List<PlayerTrackOption> options,
  ) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final accent = theme.colorScheme.primary;
    final candidateCount = options.where((option) => !option.isOff).length;
    return [
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.lg,
          AppSpace.md,
          AppSpace.lg,
          AppSpace.xs,
        ),
        child: Row(
          children: [
            Text(
              '次字幕',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Text(
                '$candidateCount 条可选 · 双字幕',
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(color: muted),
              ),
            ),
          ],
        ),
      ),
      for (final option in options)
        Builder(
          builder: (context) {
            final isExternal =
                !option.isOff &&
                _controller.externalSubtitleForTrackId(option.id) != null;
            final meta = _secondarySubtitleMeta(_controller, option);
            return ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: AppSpace.lg,
              ),
              selected: option.selected,
              selectedTileColor: accent.withValues(alpha: 0.10),
              leading: Icon(
                option.isOff
                    ? Icons.subtitles_off_outlined
                    : (isExternal
                          ? Icons.description_outlined
                          : Icons.subtitles_outlined),
                size: 20,
                color: option.selected ? accent : muted,
              ),
              title: Text(
                option.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: meta == null
                  ? null
                  : Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
              trailing: option.selected
                  ? Icon(Icons.check, size: 18, color: accent)
                  : null,
              onTap: () => Navigator.of(context).pop(option),
            );
          },
        ),
    ];
  }

  /// 次字幕选中：写内核 → 落盘 → 本集立即生效（不重开、不切集）。
  ///
  /// 写内核与偏移同一条通道（[_enqueueWrite] → `selectSecondarySubtitle` 的
  /// 白名单 → 写 → 回读），失败只提示不抛：不是 NativePlayer、被白名单拒、
  /// 回读不匹配都只让这一条不生效，播放照旧。
  ///
  /// 落盘仍走 [_livePatchOptions]（extension 里不调 `setState`）：它同步更新
  /// 页面字段 [_options]、落盘，并把整表 mpv 属性排进写入队列——所以下次打开
  /// 菜单读到的就是这次的选中态，换集也沿用。
  Future<void> _selectSecondarySubtitle(String id) async {
    var applied = false;
    try {
      applied = await _enqueueWrite(
        () => _controller.selectSecondarySubtitle(id),
      );
    } catch (error) {
      // 控制器已把「不是 NativePlayer / 白名单拒 / 回读不匹配」降级成 false；
      // 走得到这里的只有意外异常，同样只提示，不让点一下菜单就崩。
      widget.state.log.warning('次字幕写入异常 $error', scope: 'subtitle');
    }
    if (!mounted) return;
    if (applied) {
      widget.state.log.info(
        '次字幕已切换 secondary-sid=${_controller.secondarySubtitleId}',
        scope: 'subtitle',
      );
      return;
    }
    final rejected = _controller.rejectedMpvProperties;
    final reason = rejected.isNotEmpty
        ? rejected.map((entry) => entry.reason).join('；')
        : _controller.lastEngineError ?? '当前内核不支持';
    final message = '次字幕未生效：$reason';
    widget.state.log.warning(message, scope: 'subtitle');
    _showPlayerMessage(message, kind: ToastKind.error);
  }

  /// 「字幕延迟 / 音轨延迟」一行：当前值 + −0.1 秒 / 重置 / +0.1 秒。
  ///
  /// 为什么放在字幕菜单：偏移就是「字幕对不上/音画不同步」时的对轴动作，用户
  /// 来这儿找字幕源时顺手就能调；另开一个入口只会让对轴要跑两趟。
  Widget _trackOffsetTile(
    TrackOffsetKind kind, {
    required VoidCallback onChanged,
  }) {
    final current = _options.trackOffset(kind);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      child: Row(
        children: [
          Icon(
            kind == TrackOffsetKind.subtitle
                ? Icons.subtitles_outlined
                : Icons.audiotrack,
            size: 20,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${kind.label}延迟'),
                Text(
                  formatTrackOffsetSeconds(current.milliseconds),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.remove_circle_outline),
            tooltip: '${kind.label}延迟 -0.1 秒',
            onPressed: () => _stepTrackOffset(
              kind,
              -_trackOffsetStepMs,
              onChanged: onChanged,
            ),
          ),
          TextButton(
            onPressed: current.isZero
                ? null
                : () => _setTrackOffset(kind, 0, onChanged: onChanged),
            child: const Text('重置'),
          ),
          IconButton(
            icon: const Icon(Icons.add_circle_outline),
            tooltip: '${kind.label}延迟 +0.1 秒',
            onPressed: () => _stepTrackOffset(
              kind,
              _trackOffsetStepMs,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }

  /// 走一步（±0.1 秒）。顶到 ±60 秒就只提示：不再写盘、不写内核。
  void _stepTrackOffset(
    TrackOffsetKind kind,
    int deltaMilliseconds, {
    required VoidCallback onChanged,
  }) {
    final current = _options.trackOffset(kind);
    final stepped = current.copyWith(
      milliseconds: current.milliseconds + deltaMilliseconds,
    );
    if (stepped == current) {
      // 到哪一端就报哪一端：写死上半界会让 −60 秒时提示「已到 +60.0 秒」。
      final bound = current.milliseconds > 0
          ? TrackOffset.maxMilliseconds
          : -TrackOffset.maxMilliseconds;
      _showPlayerMessage(
        '${kind.label}延迟已到 ${formatTrackOffsetSeconds(bound)}，无法再调整',
      );
      return;
    }
    _setTrackOffset(kind, stepped.milliseconds, onChanged: onChanged);
  }

  /// 落盘 + 写内核 + 刷新弹层。
  ///
  /// extension 里不能调 `setState`，所以刷新走页面方法 [_livePatchOptions]：
  /// 它同步更新页面字段 `_options`、落盘，并把整表 mpv 属性（含两个偏移）
  /// 排进写入队列。
  void _setTrackOffset(
    TrackOffsetKind kind,
    int milliseconds, {
    required VoidCallback onChanged,
  }) {
    // 夹取在 TrackOffset 构造里做：界面永远拿不到越界值。
    final next = TrackOffset(kind: kind, milliseconds: milliseconds);
    _livePatchOptions(_options.withTrackOffset(next));
    if (kind == TrackOffsetKind.subtitle) {
      _subtitleTools.update(_controller, next.milliseconds);
    }
    unawaited(_applyTrackOffset(next));
    onChanged();
  }

  /// 写内核；失败只说原因，不阻断播放（与「音量归一」同一处理）。
  Future<void> _applyTrackOffset(TrackOffset offset) async {
    final applied = await _enqueueWrite(
      () => _controller.setTrackOffset(offset),
    );
    if (!mounted || applied) return;
    final rejected = _controller.rejectedMpvProperties;
    final reason = rejected.isNotEmpty
        ? rejected.map((entry) => entry.reason).join('；')
        : _controller.lastEngineError ?? '当前内核不支持';
    final message =
        '${offset.kind.label}延迟 '
        '${formatTrackOffsetSeconds(offset.milliseconds)} 未生效：$reason';
    widget.state.log.warning(message, scope: 'player');
    _showPlayerMessage(message, kind: ToastKind.error);
  }

  Future<void> _showSubtitleStyleSettings() async {
    var draft = _subtitleStyle;
    final result = await showPlayerGlassSheet<SubtitleStyle>(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('字幕样式', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 4),
                Text(
                  '去除黑色字幕底框，并调整字幕位置、描边和时间偏移。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 18),
                Text('文字颜色', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  children: [
                    for (final choice in subtitleColorChoices)
                      InkWell(
                        onTap: () => setModalState(
                          () => draft = draft.copyWith(
                            textColorValue: choice.value,
                          ),
                        ),
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color(choice.value),
                          ),
                          child: draft.textColorValue == choice.value
                              ? Icon(
                                  Icons.check,
                                  size: 20,
                                  color:
                                      Color(choice.value).computeLuminance() >
                                          0.5
                                      ? Colors.black
                                      : Colors.white,
                                )
                              : null,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Text(
                  '字幕底色（默认透明）',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Slider(
                  value: draft.backgroundOpacity,
                  min: 0,
                  max: 0.8,
                  divisions: 8,
                  label: '${(draft.backgroundOpacity * 100).round()}%',
                  onChanged: (value) => setModalState(
                    () => draft = draft.copyWith(backgroundOpacity: value),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '描边宽度 ${draft.outlineWidth.toStringAsFixed(1)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Slider(
                  value: draft.outlineWidth,
                  min: 0,
                  max: 4,
                  divisions: 8,
                  label: draft.outlineWidth.toStringAsFixed(1),
                  onChanged: (value) => setModalState(
                    () => draft = draft.copyWith(outlineWidth: value),
                  ),
                ),
                Text(
                  '字号 ${((draft.textScale) * 100).round()}%',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Slider(
                  value: draft.textScale,
                  min: 0.6,
                  max: 1.8,
                  divisions: 12,
                  label: '${(draft.textScale * 100).round()}%',
                  onChanged: (value) => setModalState(
                    () => draft = draft.copyWith(textScale: value),
                  ),
                ),
                Text(
                  '字幕位置 ${draft.bottomPadding.round()}dp',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Slider(
                  value: draft.bottomPadding,
                  min: 0,
                  max: 120,
                  divisions: 12,
                  label: '${draft.bottomPadding.round()}dp',
                  onChanged: (value) => setModalState(
                    () => draft = draft.copyWith(bottomPadding: value),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => setModalState(() {
                        draft = SubtitleStyle.defaults;
                      }),
                      child: const Text('恢复默认'),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(draft),
                      child: const Text('应用'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (result == null || !mounted) return;
    _applySubtitleStyle(result);
  }
}
