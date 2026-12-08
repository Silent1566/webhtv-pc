/// 设置明细页：播放参数、弹幕源、直播、分组规则、出站代理、DoH、浏览器内核与「关于与数据」。
///
/// 独立路由自行监听 AppState，避免受控开关视觉回弹。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/anime4k.dart';
import '../core/doh.dart';
import '../core/doh_settings.dart';
import '../core/live_site_keywords.dart';
import '../core/outbound_proxy.dart';
import '../core/player_options.dart';
import '../core/site_group_rules.dart';
import '../core/voice_enhancement.dart';
import '../services/app_paths.dart';
import '../state/app_state.dart';
import 'glass_dialog.dart';
import 'app.dart';
import 'browser_component_settings.dart';
import 'intro_skip_options_page.dart';
import 'settings_layout.dart';
import 'toast.dart';
import 'tokens.dart';

/// 设置中枢与明细页共用原有的 DoH 状态说明。
String dohStatusText(AppState state) {
  final endpoints = DohEndpoint.parseList(state.config?.doh);
  final hosts = DohHostMap.parse(state.config?.hosts);
  final buffer = StringBuffer('配置提供 ${endpoints.length} 个 DoH 服务商');
  if (endpoints.isNotEmpty) {
    buffer.write(
      '（${endpoints.map((e) => e.name.isEmpty ? redactDohUrl(e.url) : e.name).join("、")}）',
    );
  }
  buffer.write('、${hosts.entries.length} 条 hosts 静态映射');
  if (endpoints.isEmpty && hosts.isEmpty && !state.dohSettings.hasCustomUrl) {
    buffer.write('；两者都为空时 DoH 不生效，可在这里填自定义端点');
  }
  return buffer.toString();
}

/// 播放参数明细页：解码、连播、倍速、回退与缓存上限。
class PlaybackOptionsPage extends StatelessWidget {
  const PlaybackOptionsPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final theme = Theme.of(context);
        final playbackCore = state.playerOptions.playbackCore;
        // MPV 专属选项在 MDK 下只置灰，已保存的取值原样保留，切回即可用。
        final mpvCore = playbackCore == PlayerCore.mpv;
        return SettingsDetailScaffold(
          title: '播放参数',
          wallpaperUrl: state.config?.wallpaper,
          description: '解码、连播、缓存与失败回退；改动即时保存。',
          children: [
            SettingsSection(
              title: '播放',
              children: [
                Column(
                  key: const ValueKey('settings-player-options'),
                  children: [
                    ListTile(
                      key: const ValueKey('settings-player-core'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('播放核心'),
                      subtitle: Text(
                        mpvCore
                            ? 'MPV 内置解码，音频直通与多轨字幕由它负责；'
                                  '此处设置后续播放的默认核心，不打断当前播放；也可在播放器内立即切换。'
                            : 'MDK 走系统解码，失败时回退软件解码；'
                                  '此处设置后续播放的默认核心，不打断当前播放；也可在播放器内立即切换。'
                                  '下面的「仅 MPV」选项在 MDK 下置灰，取值保留。',
                      ),
                      trailing: SettingsDropdown<PlayerCore>(
                        key: const ValueKey('settings-player-core-menu'),
                        value: playbackCore,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final core in PlayerCore.values)
                            DropdownMenuItem(
                              value: core,
                              child: Text(core.label),
                            ),
                        ],
                        onChanged: (core) async {
                          if (core == null || core == playbackCore) return;
                          await state.setPlayerOptions(
                            state.playerOptions.copyWith(playbackCore: core),
                          );
                        },
                      ),
                    ),
                    _switch(
                      'settings-player-hardware-decoding',
                      '硬件解码',
                      '关闭后强制软解；花屏/绿屏时可作为排查手段',
                      state.playerOptions.hardwareDecoding,
                      (value) async {
                        await state.setPlayerOptions(
                          state.playerOptions.copyWith(hardwareDecoding: value),
                        );
                      },
                    ),
                    _switch(
                      'settings-player-thumbnail-preview',
                      '导航栏缩略图',
                      '默认关闭；开启可能增加网络请求，仅点播且时长已知时可用',
                      state.playerOptions.showThumbnailPreview,
                      (value) async {
                        await state.setPlayerOptions(
                          state.playerOptions.copyWith(
                            showThumbnailPreview: value,
                          ),
                        );
                      },
                    ),
                    _switch(
                      'settings-player-drag-pause',
                      '拖动进度条时暂停',
                      '拖动时先暂停，松手回到拖动前的播放状态；关闭则拖动中继续播放',
                      state.playerOptions.dragPause,
                      (value) async {
                        await state.setPlayerOptions(
                          state.playerOptions.copyWith(dragPause: value),
                        );
                      },
                    ),
                    _switch(
                      'settings-player-auto-next',
                      '自动连播下一集',
                      '关闭后播完当前集会停住；循环模式优先于该开关',
                      state.playerOptions.autoNext,
                      (value) async {
                        await state.setPlayerOptions(
                          state.playerOptions.copyWith(autoNext: value),
                        );
                      },
                    ),
                    ListTile(
                      key: const ValueKey('settings-player-long-press-speed'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('长按画面倍速'),
                      subtitle: Text(
                        '按住画面期间临时 ${_speedText(state.playerOptions.longPressSpeed)} 播放，松开恢复原速',
                      ),
                      trailing: SettingsDropdown<double>(
                        value: state.playerOptions.longPressSpeed,
                        underline: const SizedBox.shrink(),
                        items: _speedItems(state.playerOptions.longPressSpeed),
                        onChanged: (speed) async {
                          if (speed == null) return;
                          await state.setPlayerOptions(
                            state.playerOptions.copyWith(longPressSpeed: speed),
                          );
                        },
                      ),
                    ),
                    _doubleClickActionTile(
                      'left',
                      '左半屏双击',
                      state.playerOptions.doubleClickLeft,
                      (action) async {
                        await state.setPlayerOptions(
                          state.playerOptions.copyWith(doubleClickLeft: action),
                        );
                      },
                    ),
                    _doubleClickActionTile(
                      'right',
                      '右半屏双击',
                      state.playerOptions.doubleClickRight,
                      (action) async {
                        await state.setPlayerOptions(
                          state.playerOptions.copyWith(
                            doubleClickRight: action,
                          ),
                        );
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpace.sm),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '仅配置鼠标左键双击画面的动作；单击播放 / 暂停仍即时响应。'
                          '快进 / 快退用于点播，直播时不执行。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    _switch(
                      'settings-player-preload-next',
                      '预加载下一集',
                      '提前缓存支持的点播视频起播片段；短集可预载后两集',
                      state.playerOptions.preloadNext,
                      (value) async {
                        await state.setPlayerOptions(
                          state.playerOptions.copyWith(preloadNext: value),
                        );
                      },
                    ),
                    _switch(
                      'settings-player-audio-passthrough',
                      _mpvOnly('音频直通', mpvCore),
                      '交给功放/回音壁解码；接收端不支持时可能无声',
                      state.playerOptions.audioPassthrough,
                      mpvCore
                          ? (value) async {
                              await state.setPlayerOptions(
                                state.playerOptions.copyWith(
                                  audioPassthrough: value,
                                ),
                              );
                            }
                          : null,
                    ),
                    _switch(
                      'settings-player-audio-normalization',
                      _mpvOnly('音量归一', mpvCore),
                      '全局实时处理已解码音频，默认关闭；可能改变动态并增加延迟。'
                          '音频直通时不生效，设置于下次播放生效。',
                      state.playerOptions.audioNormalization,
                      mpvCore
                          ? (value) async {
                              await state.setPlayerOptions(
                                state.playerOptions.copyWith(
                                  audioNormalization: value,
                                ),
                              );
                            }
                          : null,
                    ),
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      enabled: mpvCore,
                      title: Text(_mpvOnly('人声增强', mpvCore)),
                      subtitle: const Text(
                        '以均衡器增强对白频段，不是 AI 人声分离。可与音量归一同时使用；'
                        '开启音频直通后不生效。设置于下次播放生效，播放器菜单可即时切换。',
                      ),
                      trailing: SettingsDropdown<VoiceEnhancementPreset>(
                        key: const ValueKey(
                          'settings-player-voice-enhancement',
                        ),
                        value: state.playerOptions.voiceEnhancement,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final preset in VoiceEnhancementPreset.values)
                            DropdownMenuItem(
                              value: preset,
                              child: Text(preset.label),
                            ),
                        ],
                        onChanged: mpvCore
                            ? (preset) async {
                                if (preset == null) return;
                                await state.setPlayerOptions(
                                  state.playerOptions.copyWith(
                                    voiceEnhancement: preset,
                                  ),
                                );
                              }
                            : null,
                      ),
                    ),
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      enabled: mpvCore,
                      title: Text(_mpvOnly('Anime4K 实时超分', mpvCore)),
                      subtitle: const Text(
                        '实时处理会增加 GPU 负载，卡顿时可降低档位或关闭；'
                        '着色器不可用时回退普通画面。设置于下次播放生效，播放器菜单可即时切换。',
                      ),
                      trailing: SettingsDropdown<Anime4kPreset>(
                        key: const ValueKey('settings-player-anime4k'),
                        value: state.playerOptions.anime4k,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final preset in Anime4kPreset.values)
                            DropdownMenuItem(
                              value: preset,
                              child: Text(preset.label),
                            ),
                        ],
                        onChanged: mpvCore
                            ? (preset) async {
                                if (preset == null) return;
                                await state.setPlayerOptions(
                                  state.playerOptions.copyWith(anime4k: preset),
                                );
                              }
                            : null,
                      ),
                    ),
                    ListTile(
                      key: const ValueKey('settings-player-skip-open'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('跳过片段'),
                      subtitle: Text(
                        IntroSkipOptionsPage.summary(state.playerOptions),
                      ),
                      trailing: const Icon(Icons.chevron_right, size: 18),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => IntroSkipOptionsPage(state: state),
                        ),
                      ),
                    ),
                    ListTile(
                      key: const ValueKey('settings-player-failure-fallback'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('失败回退'),
                      subtitle: Text(state.playerOptions.failureFallback.label),
                      trailing: SettingsDropdown<PlayerFailureFallback>(
                        value: state.playerOptions.failureFallback,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final mode in PlayerFailureFallback.values)
                            DropdownMenuItem(
                              value: mode,
                              child: Text(mode.label),
                            ),
                        ],
                        onChanged: (mode) async {
                          if (mode == null) return;
                          await state.setPlayerOptions(
                            state.playerOptions.copyWith(failureFallback: mode),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
            SettingsSection(
              title: '画面',
              description: '只在片源是 HDR、显示端只能吃 SDR 时起作用；改动在下次播放生效。',
              children: [
                ListTile(
                  key: const ValueKey('settings-player-tone-mapping'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(_mpvOnly('HDR 色调映射', mpvCore)),
                  subtitle: Text(
                    '把高动态范围压回可用亮度；'
                    '换算法主要影响亮部细节与整体风格，当前为「${state.playerOptions.toneMapping.label}」',
                  ),
                  trailing: SettingsDropdown<HdrToneMapping>(
                    key: const ValueKey('settings-player-tone-mapping-menu'),
                    value: state.playerOptions.toneMapping,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final mode in HdrToneMapping.values)
                        DropdownMenuItem(value: mode, child: Text(mode.label)),
                    ],
                    onChanged: mpvCore
                        ? (mode) async {
                            if (mode == null) return;
                            await state.setPlayerOptions(
                              state.playerOptions.copyWith(toneMapping: mode),
                            );
                          }
                        : null,
                  ),
                ),
                ListTile(
                  key: const ValueKey('settings-player-hdr-peak'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(_mpvOnly('峰值亮度计算', mpvCore)),
                  subtitle: Text(
                    '按帧统计峰值后再压缩，暗场更干净但更吃性能；'
                    '当前为「${state.playerOptions.hdrPeakCompute.label}」',
                  ),
                  trailing: SettingsDropdown<HdrPeakCompute>(
                    key: const ValueKey('settings-player-hdr-peak-menu'),
                    value: state.playerOptions.hdrPeakCompute,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final mode in HdrPeakCompute.values)
                        DropdownMenuItem(value: mode, child: Text(mode.label)),
                    ],
                    onChanged: mpvCore
                        ? (mode) async {
                            if (mode == null) return;
                            await state.setPlayerOptions(
                              state.playerOptions.copyWith(
                                hdrPeakCompute: mode,
                              ),
                            );
                          }
                        : null,
                  ),
                ),
              ],
            ),
            SettingsSection(
              title: '缓存',
              children: [
                Text(
                  '缓存上限：${state.playerOptions.demuxerMaxBytesMiB} MiB'
                  '（前向）+ ${state.playerOptions.demuxerMaxBackBytesMiB} MiB（回看）'
                  '${mpvCore ? '' : '（仅 MPV）'}',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: AppSpace.md),
                SegmentedButton<int>(
                  key: const ValueKey('settings-player-cache-size'),
                  segments: const [
                    ButtonSegment(value: 128, label: Text('128 MiB')),
                    ButtonSegment(value: 256, label: Text('256 MiB')),
                    ButtonSegment(value: 512, label: Text('512 MiB')),
                  ],
                  selected: {state.playerOptions.demuxerMaxBytesMiB},
                  onSelectionChanged: mpvCore
                      ? (selection) async {
                          await state.setPlayerOptions(
                            state.playerOptions.copyWith(
                              demuxerMaxBytesMiB: selection.first,
                              demuxerMaxBackBytesMiB: (selection.first ~/ 4)
                                  .clamp(8, 512),
                            ),
                          );
                        }
                      : null,
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _switch(
    String key,
    String title,
    String subtitle,
    bool value,
    Future<void> Function(bool)? onChanged,
  ) => SwitchListTile(
    key: ValueKey(key),
    dense: true,
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: Text(subtitle),
    value: value,
    onChanged: onChanged == null ? null : (next) => onChanged(next),
  );

  /// MPV 专属控件被禁用时的标题标记：置灰但仍显示已保存的取值。
  String _mpvOnly(String title, bool mpvCore) =>
      mpvCore ? title : '$title（仅 MPV）';

  Widget _doubleClickActionTile(
    String side,
    String label,
    PlayerDoubleClickAction value,
    ValueChanged<PlayerDoubleClickAction> onChanged,
  ) => ListTile(
    key: ValueKey('settings-player-double-click-$side'),
    dense: true,
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    trailing: Semantics(
      label: label,
      child: SettingsDropdown<PlayerDoubleClickAction>(
        key: ValueKey('settings-player-double-click-$side-menu'),
        value: value,
        underline: const SizedBox.shrink(),
        items: [
          for (final action in PlayerDoubleClickAction.values)
            DropdownMenuItem(value: action, child: Text(action.label)),
        ],
        onChanged: (action) {
          if (action != null) onChanged(action);
        },
      ),
    ),
  );

  /// 倍速文案：整数不带小数点（3× 而不是 3.0×）。
  String _speedText(double speed) =>
      speed == speed.roundToDouble() ? '${speed.toInt()}×' : '$speed×';

  /// 长按倍速的下拉候选：常用档位 + 当前值。
  ///
  /// 当前值必须在候选里，否则 DropdownButton 直接断言（手改 settings.json
  /// 成 3.5× 这类区间内的值时）。去重升序，常用档不会重复出现。
  List<DropdownMenuItem<double>> _speedItems(double current) {
    final speeds = <double>{
      ...PlayerOptions.longPressSpeedChoices,
      current,
    }.toList()..sort();
    return [
      for (final speed in speeds)
        DropdownMenuItem(value: speed, child: Text(_speedText(speed))),
    ];
  }
}

/// 站点分组规则明细页。
class SiteGroupRulesPage extends StatelessWidget {
  const SiteGroupRulesPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => SettingsDetailScaffold(
        title: '站点分组规则',
        description:
            '从站点名抽取分组标记（如「木偶[盘]」→「盘」）。内置规则可单独关闭；'
            '自定义规则须含一个捕获组。',
        children: [
          Column(
            key: const ValueKey('settings-group-rules'),
            children: [
              for (final rule in state.siteGroupSettings.rules)
                SwitchListTile(
                  key: ValueKey('settings-group-rule-${rule.id}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(rule.name),
                  subtitle: Text(rule.pattern),
                  value: rule.enabled,
                  onChanged: (value) => _setGroupRuleEnabled(rule.id, value),
                  secondary: rule.builtin
                      ? null
                      : IconButton(
                          tooltip: '删除规则 ${rule.name}',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () => _removeGroupRule(rule.id),
                        ),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          SettingsActions(
            children: [
              OutlinedButton.icon(
                key: const ValueKey('settings-group-rule-add'),
                onPressed: () => _addGroupRule(context),
                icon: const Icon(Icons.add),
                label: const Text('添加自定义规则'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _setGroupRuleEnabled(String id, bool enabled) async {
    final settings = state.siteGroupSettings;
    await state.setSiteGroupSettings(
      settings.copyWith(
        rules: [
          for (final rule in settings.rules)
            if (rule.id == id) rule.copyWith(enabled: enabled) else rule,
        ],
      ),
    );
  }

  Future<void> _removeGroupRule(String id) async {
    final settings = state.siteGroupSettings;
    await state.setSiteGroupSettings(
      settings.copyWith(
        rules: [
          for (final rule in settings.rules)
            if (rule.id != id) rule,
        ],
      ),
    );
  }

  Future<void> _addGroupRule(BuildContext context) async {
    final nameController = TextEditingController();
    final patternController = TextEditingController();
    String? error;
    final result = await showGlassDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => GlassAlertDialog(
          title: const Text('添加分组规则'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('group-rule-name'),
                controller: nameController,
                decoration: const InputDecoration(labelText: '名称'),
              ),
              const SizedBox(height: AppSpace.sm),
              TextField(
                key: const ValueKey('group-rule-pattern'),
                controller: patternController,
                decoration: const InputDecoration(
                  labelText: '正则（含一个捕获组）',
                  hintText: r'\[([^\]]+)\]',
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  error!,
                  key: const ValueKey('group-rule-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final name = nameController.text.trim();
                final pattern = patternController.text.trim();
                if (name.isEmpty || pattern.isEmpty) {
                  setDialogState(() => error = '名称与正则都不能为空');
                  return;
                }
                if (!isValidSiteGroupPattern(pattern)) {
                  setDialogState(() => error = '正则无法编译');
                  return;
                }
                Navigator.of(context).pop(true);
              },
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    final name = nameController.text.trim();
    final pattern = patternController.text.trim();
    nameController.dispose();
    patternController.dispose();
    if (result != true || !context.mounted) return;
    final settings = state.siteGroupSettings;
    final id = 'custom-${DateTime.now().millisecondsSinceEpoch}';
    await state.setSiteGroupSettings(
      settings.copyWith(
        rules: [
          ...settings.rules,
          SiteGroupRule(id: id, name: name, pattern: pattern),
        ],
      ),
    );
  }
}

/// 出站代理明细页。
class OutboundProxyPage extends StatelessWidget {
  const OutboundProxyPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => SettingsDetailScaffold(
        title: '出站代理',
        wallpaperUrl: state.config?.wallpaper,
        description:
            '按域名把请求转发到 HTTP 代理（如 127.0.0.1:7890）。'
            '只影响站点/解析/字幕等出站请求，不影响本地播放代理。',
        children: [
          SwitchListTile(
            key: const ValueKey('settings-outbound-proxy-enabled'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('启用出站代理'),
            subtitle: Text(
              state.outboundProxy.isEffective
                  ? '${state.outboundProxy.validRules.length} 条规则'
                  : '未生效（没有规则或地址不合法）',
            ),
            value: state.outboundProxy.enabled,
            onChanged: (value) async {
              await state.setOutboundProxy(
                state.outboundProxy.copyWith(enabled: value),
              );
            },
          ),
          ListTile(
            key: const ValueKey('settings-outbound-proxy-default'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('默认代理'),
            subtitle: Text(
              state.outboundProxy.defaultProxyUrl.isEmpty
                  ? '未设置（未命中的域名直连）'
                  : state.outboundProxy.defaultProxyUrl,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.edit_outlined, size: 18),
            onTap: () => _editDefaultProxy(context),
          ),
          for (final (index, rule) in state.outboundProxy.rules.indexed)
            ListTile(
              key: ValueKey(
                'settings-outbound-proxy-rule-$index-${rule.proxyUrl}',
              ),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(rule.patterns.join('、')),
              subtitle: Text(rule.proxyUrl),
              trailing: IconButton(
                tooltip: '删除规则',
                icon: const Icon(Icons.delete_outline, size: 18),
                onPressed: () => _removeOutboundRule(rule),
              ),
            ),
          const SizedBox(height: AppSpace.md),
          SettingsActions(
            children: [
              OutlinedButton.icon(
                key: const ValueKey('settings-outbound-proxy-add'),
                onPressed: () => _addOutboundRule(context),
                icon: const Icon(Icons.add),
                label: const Text('添加域名规则'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _editDefaultProxy(BuildContext context) => showGlassDialog<void>(
    context: context,
    builder: (_) => ImmediateAddressDialog(
      title: '默认代理地址',
      initialValue: state.outboundProxy.defaultProxyUrl,
      hint: 'http://127.0.0.1:7890',
      validate: (text) =>
          isHttpAddress(text) &&
              OutboundProxyRule(patterns: const ['*'], proxyUrl: text).isValid
          ? null
          : '请输入完整的 http 代理地址，端口范围为 1–65535',
      save: (text) => state.setOutboundProxy(
        state.outboundProxy.copyWith(defaultProxyUrl: text),
      ),
    ),
  );

  Future<void> _addOutboundRule(BuildContext context) async {
    final patterns = TextEditingController();
    final url = TextEditingController();
    String? error;
    final result = await showGlassDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => GlassAlertDialog(
          title: const Text('添加出站代理规则'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('outbound-rule-patterns'),
                controller: patterns,
                decoration: const InputDecoration(
                  labelText: '域名（逗号分隔）',
                  hintText: 'example.com, *.example.org',
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              TextField(
                key: const ValueKey('outbound-rule-url'),
                controller: url,
                decoration: const InputDecoration(
                  labelText: '代理地址',
                  hintText: 'http://127.0.0.1:7890',
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  error!,
                  key: const ValueKey('outbound-rule-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final list = [
                  for (final part in patterns.text.split(','))
                    if (part.trim().isNotEmpty) part.trim(),
                ];
                if (list.isEmpty || url.text.trim().isEmpty) {
                  setDialogState(() => error = '域名与代理地址都不能为空');
                  return;
                }
                final rule = OutboundProxyRule(
                  patterns: list,
                  proxyUrl: url.text.trim(),
                );
                if (!rule.isValid) {
                  setDialogState(() => error = '代理地址必须是 http://host:port');
                  return;
                }
                Navigator.of(context).pop(true);
              },
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    final list = [
      for (final part in patterns.text.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
    final proxyUrl = url.text.trim();
    patterns.dispose();
    url.dispose();
    if (result != true || !context.mounted) return;
    await state.setOutboundProxy(
      state.outboundProxy.copyWith(
        rules: [
          ...state.outboundProxy.rules,
          OutboundProxyRule(patterns: list, proxyUrl: proxyUrl),
        ],
      ),
    );
  }

  Future<void> _removeOutboundRule(OutboundProxyRule rule) async {
    await state.setOutboundProxy(
      state.outboundProxy.copyWith(
        rules: [
          for (final item in state.outboundProxy.rules)
            if (item != rule) item,
        ],
      ),
    );
  }
}

/// 加密 DNS（DoH）明细页。
class DohSettingsPage extends StatelessWidget {
  const DohSettingsPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => SettingsDetailScaffold(
        title: '加密 DNS（DoH）',
        wallpaperUrl: state.config?.wallpaper,
        description: dohStatusText(state),
        children: [
          SwitchListTile(
            key: const ValueKey('settings-doh-enabled'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('启用 DoH 解析'),
            subtitle: const Text('只作用于站点/解析/字幕等出站请求；解析失败自动回落系统 DNS'),
            value: state.dohSettings.enabled,
            onChanged: (value) async {
              await state.setDohSettings(
                state.dohSettings.copyWith(enabled: value),
              );
            },
          ),
          ListTile(
            key: const ValueKey('settings-doh-endpoint'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('DoH 端点'),
            subtitle: Text(
              state.dohSettings.hasCustomUrl
                  ? redactDohUrl(state.dohSettings.url)
                  : '使用配置中的第一个有效服务商',
            ),
            onTap: () => _editDohEndpoint(context),
          ),
          ListTile(
            key: const ValueKey('settings-doh-cache'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('缓存时长'),
            subtitle: Text('${state.dohSettings.cacheMinutes} 分钟'),
            onTap: () async {
              final next = _nextDohCacheMinutes(state.dohSettings.cacheMinutes);
              await state.setDohSettings(
                state.dohSettings.copyWith(cacheMinutes: next),
              );
            },
          ),
        ],
      ),
    );
  }

  int _nextDohCacheMinutes(int current) {
    const options = [15, 60, 240, 1440];
    final index = options.indexOf(current);
    return index < 0 ? options[1] : options[(index + 1) % options.length];
  }

  Future<void> _editDohEndpoint(BuildContext context) => showGlassDialog<void>(
    context: context,
    builder: (_) => ImmediateAddressDialog(
      title: 'DoH 端点',
      initialValue: state.dohSettings.url,
      hint: 'https://dns.example.com/dns-query',
      allowClear: true,
      validate: (text) => isHttpAddress(text) && isUsableDohUrl(text)
          ? null
          : '请输入完整的 https DoH 地址',
      save: (text) =>
          state.setDohSettings(state.dohSettings.copyWith(url: text)),
    ),
  );
}

class BrowserEnginePage extends StatelessWidget {
  const BrowserEnginePage({super.key, required this.paths});

  final AppPaths paths;

  @override
  Widget build(BuildContext context) => SettingsDetailScaffold(
    title: '浏览器内核',
    description: 'Web 嗅探使用本机 Chromium 内核；仅安装你选择的本地目录或 zip，不联网下载。',
    children: [BrowserComponentSettingsSection(paths: paths)],
  );
}

/// 直播明细页：源与线路回退行为、直播站识别关键词。
class LiveSettingsPage extends StatefulWidget {
  const LiveSettingsPage({super.key, required this.state});

  final AppState state;

  @override
  State<LiveSettingsPage> createState() => _LiveSettingsPageState();
}

class _LiveSettingsPageState extends State<LiveSettingsPage> {
  static const _keyPrefix = 'live-site-keywords';
  final _keyword = TextEditingController();

  AppState get state => widget.state;

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  Future<void> _addKeyword() async {
    final value = _keyword.text.trim();
    if (value.isEmpty) return;
    _keyword.clear();
    await state.setLiveSiteKeywords([...state.liveSiteKeywords, value]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) => SettingsDetailScaffold(
      title: '直播',
      wallpaperUrl: state.config?.wallpaper,
      description: '当前源出问题时的回退顺序；改动即时保存。',
      children: [
        SwitchListTile(
          key: const ValueKey('settings-live-source-fallback'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('直播源失败时自动换源'),
          subtitle: const Text('当前源所有线路都失败后，尝试其他源的同名频道'),
          value: state.liveSettings.sourceFallback,
          onChanged: (value) async {
            await state.setLiveSettings(
              state.liveSettings.copyWith(sourceFallback: value),
            );
          },
        ),
        SwitchListTile(
          key: const ValueKey('settings-live-change-line'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('线路失败自动换线'),
          subtitle: const Text('关闭后单条线路失败直接报错，不再尝试同频道其他线路'),
          value: state.liveSettings.changeLine,
          onChanged: (value) async {
            await state.setLiveSettings(
              state.liveSettings.copyWith(changeLine: value),
            );
          },
        ),
        const SizedBox(height: 12),
        SettingsSection(
          title: '直播站识别',
          description: '站点名或站点键命中这些关键词的历史记录不进首页（只影响首页卡片，不影响历史数据）。',
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('$_keyPrefix-input'),
                    controller: _keyword,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '输入站点 key 或名称关键词',
                    ),
                    onSubmitted: (_) => _addKeyword(),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const ValueKey('$_keyPrefix-add'),
                  onPressed: _addKeyword,
                  child: const Text('添加'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            if (state.liveSiteKeywords.isEmpty)
              const Text('（空：不按关键词识别直播站）')
            else
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final value in state.liveSiteKeywords)
                    InputChip(
                      key: ValueKey('$_keyPrefix-chip-$value'),
                      label: Text(value),
                      onDeleted: () => state.setLiveSiteKeywords(
                        [...state.liveSiteKeywords]..remove(value),
                      ),
                    ),
                ],
              ),
            const SizedBox(height: 8),
            SettingsActions(
              children: [
                OutlinedButton(
                  key: const ValueKey('$_keyPrefix-reset'),
                  onPressed: () =>
                      state.setLiveSiteKeywords(liveSiteDefaultKeywords),
                  child: const Text('恢复默认'),
                ),
              ],
            ),
          ],
        ),
      ],
    ),
  );
}

/// 「关于与数据」：本机目录、缓存维护、启动信息与隐私说明。
///
/// 这三块都是「查一次就够」的长文本；留在分类页里会把结尾拉得很长，
/// 而它们的主要用途是排查时被复制出去。
class AboutDataPage extends StatelessWidget {
  const AboutDataPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final info = state.startupInfo;
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => SettingsDetailScaffold(
        title: '关于与数据',
        description: '本机目录、缓存维护与版本身份；复制类操作都只读。',
        children: [
          SettingsSection(
            title: '本地数据',
            children: [
              SelectableText(
                '配置：${state.paths.configDir}\n'
                '数据：${state.paths.dataDir}\n'
                '缓存：${state.paths.cacheDir}\n'
                '日志：${state.paths.logDir}',
              ),
              const SizedBox(height: AppSpace.md),
              SettingsActions(
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      await state.resetCache();
                      if (context.mounted) {
                        showToast('缓存目录已重建', kind: ToastKind.success);
                      }
                    },
                    icon: const Icon(Icons.cleaning_services_outlined),
                    label: const Text('清理缓存目录'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: state.log.export()),
                      );
                      if (context.mounted) {
                        showToast('已复制脱敏日志', kind: ToastKind.success);
                      }
                    },
                    icon: const Icon(Icons.copy_all_outlined),
                    label: const Text('复制脱敏日志'),
                  ),
                ],
              ),
            ],
          ),
          SettingsSection(
            title: '运行信息',
            children: [
              if (info == null)
                const Text('启动信息尚未就绪。')
              else
                SelectableText(info.detailLines),
            ],
          ),
          SettingsSection(
            title: '隐私与合规',
            children: [
              const SelectableText(usageBoundaryNotice),
              const SizedBox(height: AppSpace.sm),
              const Text(
                '• 遥测与崩溃上报：关闭（未实现上报通道）\n'
                '• 站点配置同步：关闭（Phase 4 能力）\n'
                '• 自动更新：不更新站源，仅更新应用本体',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 地址是否可用：必须是 http/https、host 非空、端口合法。
///
/// 公开而不是留在本文件私有：弹幕设置新页（`danmaku_settings_page.dart`）也用
/// 同一套校验，复制一份的结果是两页对「什么算合法地址」给出不同答案。
bool isHttpAddress(String text) {
  final uri = Uri.tryParse(text);
  return !RegExp(r'\s').hasMatch(text) &&
      uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      (!uri.hasPort || (uri.port > 0 && uri.port <= 65535));
}

/// 即时保存的地址编辑框：有效修改立刻落盘，没有「保存 / 取消」两个按钮。
///
/// 公开而不是留在本文件私有：弹幕设置新页（`danmaku_settings_page.dart`）也用它，
/// 两处都靠「输入即保存 + 实时 errorText」表达同一件事，复制一份必然分叉。
class ImmediateAddressDialog extends StatefulWidget {
  const ImmediateAddressDialog({
    super.key,
    required this.title,
    required this.initialValue,
    required this.hint,
    required this.validate,
    required this.save,
    this.allowClear = false,
  });
  final String title;
  final String initialValue;
  final String hint;
  final String? Function(String) validate;
  final Future<bool> Function(String) save;
  final bool allowClear;
  @override
  State<ImmediateAddressDialog> createState() => ImmediateAddressDialogState();
}

class ImmediateAddressDialogState extends State<ImmediateAddressDialog> {
  late final TextEditingController _controller;
  String? _error;
  String? _status;
  String? _saveError;
  int _revision = 0;
  late String _lastValue;
  @override
  void initState() {
    super.initState();
    _lastValue = widget.initialValue;
    _controller = TextEditingController(text: _lastValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _change(String raw) async {
    final revision = ++_revision;
    final text = raw.trim();
    final error = text.isEmpty ? null : widget.validate(text);
    setState(() {
      _error = error;
      _status = null;
    });
    if (error != null || (text == _lastValue && _saveError == null)) return;
    _lastValue = text;
    setState(() => _status = '正在自动保存…');
    bool saved;
    try {
      saved = await widget.save(text);
    } catch (_) {
      saved = false;
    }
    if (!mounted || text != _lastValue) return;
    setState(() {
      _saveError = saved ? null : '自动保存失败，请重新修改后重试';
      if (revision == _revision) {
        _status = saved ? '已自动保存' : _saveError;
      }
    });
  }

  @override
  Widget build(BuildContext context) => GlassAlertDialog(
    title: Text(widget.title),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(hintText: widget.hint, errorText: _error),
          onChanged: _change,
        ),
        const SizedBox(height: 8),
        Text(
          _status ?? '有效修改即生效并自动保存',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (_saveError != null && _saveError != _status) ...[
          const SizedBox(height: 8),
          Text(
            _saveError!,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    ),
    actions: [
      if (widget.allowClear)
        TextButton(
          onPressed: () {
            _controller.clear();
            _change('');
          },
          child: const Text('清空'),
        ),
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('关闭'),
      ),
    ],
  );
}
