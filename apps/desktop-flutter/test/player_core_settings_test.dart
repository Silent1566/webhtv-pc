import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/settings_detail_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';

const _captureKey = ValueKey('player-core-settings-capture');
const _coreMenuKey = ValueKey('settings-player-core-menu');
const _passthroughKey = ValueKey('settings-player-audio-passthrough');
const _normalizationKey = ValueKey('settings-player-audio-normalization');
const _toneMappingKey = ValueKey('settings-player-tone-mapping-menu');
const _hdrPeakKey = ValueKey('settings-player-hdr-peak-menu');
const _cacheKey = ValueKey('settings-player-cache-size');
const _hardwareKey = ValueKey('settings-player-hardware-decoding');
const _dragPauseKey = ValueKey('settings-player-drag-pause');
const _autoNextKey = ValueKey('settings-player-auto-next');

/// MPV 专属控件被禁用时留在标题上的标记。
const _mpvOnlyMark = '仅 MPV';

/// 核心选择器必须提供的两项，且 MPV 在前（默认核心）。
const _coreOrder = <PlayerCore>[PlayerCore.mpv, PlayerCore.mdk];

void main() {
  late Directory temp;
  late AppPaths paths;
  late AppState state;
  late UiPreferencesStore store;
  late String settingsPath;

  setUpAll(() async {
    final fontPath = Platform.environment['SETTINGS_CJK_FONT'];
    if (fontPath != null) {
      final bytes = File(fontPath).readAsBytesSync();
      final loader = FontLoader('Roboto')
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    }
  });

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('webhtv-player-core-settings-');
    paths = AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/config',
        'data': '${temp.path}/data',
        'cache': '${temp.path}/cache',
        'state': '${temp.path}/logs',
      },
    );
    settingsPath = '${temp.path}/settings.json';
    store = UiPreferencesStore(path: settingsPath);
    await store.load();
    state = AppState(paths: paths, log: LogService());
    state.attachUiPreferences(store);
  });

  tearDown(() {
    state.dispose();
    expect(temp.absolute.path, startsWith(Directory.systemTemp.absolute.path));
    expect(
      temp.path.split(Platform.pathSeparator).last,
      startsWith('webhtv-player-core-settings-'),
    );
    temp.deleteSync(recursive: true);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
    Brightness brightness = Brightness.dark,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _captureKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(brightness),
          home: PlaybackOptionsPage(state: state),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> reloadAndExpect(
    WidgetTester tester,
    PlayerOptions options,
  ) async {
    final reloaded = UiPreferencesStore(path: settingsPath);
    await tester.runAsync(() async {
      // 真实写盘队列在 real zone 里跑完再读文件。
      await Future<void>.delayed(Duration.zero);
      await reloaded.load();
    });
    await tester.pumpAndSettle();
    expect(reloaded.playerOptions, options);
  }

  /// ListView 懒建：屏幕外的行可能还没进树，先滚进视口再断言。
  Future<void> reveal(WidgetTester tester, Finder finder) async {
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        finder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  /// 只用真实的指针事件切换核心（不直接改 state）。
  ///
  /// 选完必须把**真实事件循环**让出来：偏好写盘走的是真实 IO，假时钟推不动它
  /// （与 `phase8_settings_entries_test.dart` 文件头同一条约定），不让出来的话
  /// 断言拿到的是「状态已改、界面还没收到通知」的中间态。
  Future<void> selectCore(WidgetTester tester, PlayerCore core) async {
    final menu = find.byKey(_coreMenuKey);
    await reveal(tester, menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text(core.label).last);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 32)),
    );
    await tester.pumpAndSettle();
  }

  /// 当前焦点是否落在核心选择器上（按 key 查祖先，不依赖具体控件类型）。
  bool coreMenuFocused() {
    var found = false;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
      element,
    ) {
      if (element.widget.key == _coreMenuKey) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  Future<void> seed(WidgetTester tester, PlayerOptions options) async {
    await tester.runAsync(() => state.setPlayerOptions(options));
    await tester.pumpAndSettle();
  }

  /// 除核心以外全部留在非默认值上：切换核心不得顺手改动它们。
  const seeded = PlayerOptions(
    hardwareDecoding: false,
    autoNext: false,
    dragPause: false,
    longPressSpeed: 3.5,
    audioPassthrough: true,
    audioNormalization: true,
    toneMapping: HdrToneMapping.bt2390,
    hdrPeakCompute: HdrPeakCompute.on,
    demuxerMaxBytesMiB: 512,
    demuxerMaxBackBytesMiB: 128,
  );

  testWidgets('MPV 是默认核心，选择器只有 MPV 与 MDK 且 MPV 在前', (tester) async {
    await pumpPage(tester);
    final dropdown = tester.widget<DropdownButton<PlayerCore>>(
      find.byKey(_coreMenuKey),
    );
    expect(dropdown.value, PlayerCore.mpv, reason: '默认核心必须是 MPV');
    expect(dropdown.items!.map((item) => item.value), _coreOrder);
    expect(dropdown.onChanged, isNotNull, reason: '选择器必须可点');
    expect(state.playerOptions.playbackCore, PlayerCore.mpv);
    expect(find.text('播放核心'), findsOneWidget);
  });

  testWidgets('核心选择器位于硬件解码之上（第一组最前）', (tester) async {
    await pumpPage(tester);
    final coreY = tester.getTopLeft(find.byKey(_coreMenuKey)).dy;
    final hardwareY = tester.getTopLeft(find.byKey(_hardwareKey)).dy;
    expect(coreY, lessThan(hardwareY), reason: '核心选择必须排在硬件解码之前');
  });

  testWidgets('选中 MDK 立即落盘，真实 store 重载后核心仍是 MDK', (tester) async {
    await seed(tester, seeded);
    await pumpPage(tester);

    await selectCore(tester, PlayerCore.mdk);

    final expected = seeded.copyWith(playbackCore: PlayerCore.mdk);
    expect(state.playerOptions.toJson(), expected.toJson());
    await reloadAndExpect(tester, expected);

    final raw = jsonDecode(File(settingsPath).readAsStringSync()) as Map;
    expect((raw['player'] as Map)['playbackCore'], 'mdk');
  });

  testWidgets('核心说明写明重新打开播放器后生效，且不声称已经切换成功', (tester) async {
    await pumpPage(tester);
    expect(
      find.textContaining('重新打开播放器'),
      findsWidgets,
      reason: '必须说明生效时机',
    );

    await selectCore(tester, PlayerCore.mdk);

    await tester.pumpAndSettle();

    expect(
      find.textContaining('重新打开播放器'),
      findsWidgets,
      reason: '选中 MDK 后生效时机的说明不得消失',
    );
    expect(
      find.textContaining('系统解码'),
      findsWidgets,
      reason: 'MDK 必须说明走系统解码并可回退软件',
    );
    expect(find.byType(SnackBar), findsNothing);
    expect(
      find.textContaining('已切换'),
      findsNothing,
      reason: '不得用提示暗示 MDK 已经开始播放',
    );
  });

  testWidgets('MDK 下 MPV 专属控件禁用并标记，取值照旧显示', (tester) async {
    await seed(tester, seeded);
    await pumpPage(tester);
    await selectCore(tester, PlayerCore.mdk);

    final passthrough = find.byKey(_passthroughKey);
    await reveal(tester, passthrough);
    final passthroughTile = tester.widget<SwitchListTile>(passthrough);
    expect(passthroughTile.onChanged, isNull, reason: '音频直通仅 MPV 生效');
    expect(passthroughTile.value, isTrue, reason: '禁用的控件仍要显示已保存的取值');
    expect(
      find.descendant(
        of: passthrough,
        matching: find.textContaining(_mpvOnlyMark),
      ),
      findsOneWidget,
    );

    final normalization = find.byKey(_normalizationKey);
    await reveal(tester, normalization);
    final normalizationTile = tester.widget<SwitchListTile>(normalization);
    expect(normalizationTile.onChanged, isNull, reason: 'dynaudnorm 仅 MPV 生效');
    expect(normalizationTile.value, isTrue);
    expect(
      find.descendant(
        of: normalization,
        matching: find.textContaining(_mpvOnlyMark),
      ),
      findsOneWidget,
    );

    final toneMapping = find.byKey(_toneMappingKey);
    await reveal(tester, toneMapping);
    final toneDropdown = tester.widget<DropdownButton<HdrToneMapping>>(
      toneMapping,
    );
    expect(toneDropdown.onChanged, isNull, reason: 'HDR 色调映射仅 MPV 生效');
    expect(toneDropdown.value, HdrToneMapping.bt2390, reason: '禁用也要显示已选值');
    expect(find.textContaining(_mpvOnlyMark), findsWidgets);

    final hdrPeak = find.byKey(_hdrPeakKey);
    await reveal(tester, hdrPeak);
    final peakDropdown = tester.widget<DropdownButton<HdrPeakCompute>>(hdrPeak);
    expect(peakDropdown.onChanged, isNull, reason: '峰值亮度计算仅 MPV 生效');
    expect(peakDropdown.value, HdrPeakCompute.on);

    final cache = find.byKey(_cacheKey);
    await reveal(tester, cache);
    final cacheButton = tester.widget<SegmentedButton<int>>(cache);
    expect(cacheButton.onSelectionChanged, isNull, reason: 'MiB 缓存上限仅 MPV 生效');
    expect(cacheButton.selected, {512}, reason: '禁用也要显示已保存的档位');

    // 硬解与普通播放开关不受核心影响。
    final hardware = find.byKey(_hardwareKey);
    await reveal(tester, hardware);
    expect(tester.widget<SwitchListTile>(hardware).onChanged, isNotNull);

    final dragPause = find.byKey(_dragPauseKey);
    await reveal(tester, dragPause);
    expect(tester.widget<SwitchListTile>(dragPause).onChanged, isNotNull);

    final autoNext = find.byKey(_autoNextKey);
    await reveal(tester, autoNext);
    expect(tester.widget<SwitchListTile>(autoNext).onChanged, isNotNull);

    expect(tester.takeException(), isNull);
  });

  testWidgets('切回 MPV 后 MPV 专属控件恢复可用，取值一个不丢', (tester) async {
    await seed(tester, seeded.copyWith(playbackCore: PlayerCore.mdk));
    await pumpPage(tester);

    await selectCore(tester, PlayerCore.mpv);

    final passthrough = find.byKey(_passthroughKey);
    await reveal(tester, passthrough);
    final passthroughTile = tester.widget<SwitchListTile>(passthrough);
    expect(passthroughTile.onChanged, isNotNull);
    expect(passthroughTile.value, isTrue);

    final normalization = find.byKey(_normalizationKey);
    await reveal(tester, normalization);
    expect(tester.widget<SwitchListTile>(normalization).onChanged, isNotNull);

    final toneMapping = find.byKey(_toneMappingKey);
    await reveal(tester, toneMapping);
    final toneDropdown = tester.widget<DropdownButton<HdrToneMapping>>(
      toneMapping,
    );
    expect(toneDropdown.onChanged, isNotNull);
    expect(toneDropdown.value, HdrToneMapping.bt2390);

    final hdrPeak = find.byKey(_hdrPeakKey);
    await reveal(tester, hdrPeak);
    final peakDropdown = tester.widget<DropdownButton<HdrPeakCompute>>(hdrPeak);
    expect(peakDropdown.onChanged, isNotNull);
    expect(peakDropdown.value, HdrPeakCompute.on);

    final cache = find.byKey(_cacheKey);
    await reveal(tester, cache);
    final cacheButton = tester.widget<SegmentedButton<int>>(cache);
    expect(cacheButton.onSelectionChanged, isNotNull);
    expect(cacheButton.selected, {512});

    expect(
      find.textContaining(_mpvOnlyMark),
      findsNothing,
      reason: '切回 MPV 后不该再有「仅 MPV」标记',
    );
    await reloadAndExpect(tester, seeded);
  });

  testWidgets('键盘可以选中 MDK 并落盘', (tester) async {
    await pumpPage(tester);
    // 整页几十个控件，Tab 序里找到核心选择器需要足够的步数。
    for (var tabs = 0; tabs < 64; tabs++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      if (coreMenuFocused()) break;
    }
    expect(
      coreMenuFocused(),
      isTrue,
      reason: '核心选择器必须进入 Tab 序',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(state.playerOptions.playbackCore, PlayerCore.mdk);
    await reloadAndExpect(tester, state.playerOptions);
  });

  for (final brightness in [Brightness.dark, Brightness.light]) {
    final mode = brightness == Brightness.dark ? 'dark' : 'light';
    testWidgets('1024x640 $mode 渲染：MDK 选中且无溢出', (tester) async {
      await pumpPage(
        tester,
        size: const Size(1024, 640),
        brightness: brightness,
      );
      await selectCore(tester, PlayerCore.mdk);
      expect(tester.takeException(), isNull, reason: '1024x640 不得溢出');

      final phase = Platform.environment['MDK_SETTINGS_CAPTURE_PHASE'];
      if (phase == null) {
        expect(
          tester
              .widget<DropdownButton<PlayerCore>>(find.byKey(_coreMenuKey))
              .value,
          PlayerCore.mdk,
        );
        return;
      }

      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(_captureKey),
      );
      final output = Directory('../../.local/mdk-settings-evidence')
        ..createSync(recursive: true);
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          expect(image.width, 1024);
          expect(image.height, 640);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File(
            '${output.path}/$phase-1024x640-$mode-top.png',
          ).writeAsBytesSync(bytes!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });

      // 第二张：滚到 MPV 专属控件，取证「禁用但仍显示已保存取值」。
      await tester.scrollUntilVisible(
        find.byKey(_cacheKey),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File(
            '${output.path}/$phase-1024x640-$mode-mpv-only-gated.png',
          ).writeAsBytesSync(bytes!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
    });
  }
}
