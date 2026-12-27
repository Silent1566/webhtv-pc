import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/config_pages.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'phase5_sync_ui_test.dart' as fixture;

void main() {
  late Directory temp;
  late AppState state;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('tmdb-omdb-key-');
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': p.join(temp.path, 'config'),
          'data': p.join(temp.path, 'data'),
          'cache': p.join(temp.path, 'cache'),
          'state': p.join(temp.path, 'logs'),
        },
      ),
      log: LogService(),
      androidBridgeService: fixture.FakeBridge(),
    );
    await state.bootstrap();
  });

  tearDown(() async {
    state.dispose();
    await temp.delete(recursive: true);
  });

  /// `testWidgets` 的时钟是假的：真实文件 I/O 必须借 `runAsync` 窗口推进。
  Future<void> settleIo(WidgetTester tester, {int rounds = 90}) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 16)),
      );
    }
    await tester.pumpAndSettle();
  }

  test('redactedOmdbApiKey 只保留末 4 位', () {
    const key = 'abcdef1234567890';
    final redacted = const TmdbConfig(omdbApiKey: key).redactedOmdbApiKey;

    expect(redacted, '****7890');
    expect(redacted.contains(key), isFalse);
    expect(redacted.contains('abcdef'), isFalse);
  });

  test('omdbApiKey 非空时 toJson/fromJson 往返', () {
    const key = 'omdb-roundtrip-key';
    final json = const TmdbConfig(omdbApiKey: key).toJson();

    expect(json['omdbApiKey'], key);
    expect(TmdbConfig.fromJson(json).omdbApiKey, key);
    expect(const TmdbConfig().toJson().containsKey('omdbApiKey'), isFalse);
  });

  testWidgets('OMDB 输入框可掩码切换，保存后写入草稿配置', (tester) async {
    tester.view.physicalSize = const Size(1400, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: TmdbSettingsPage(state: state),
      ),
    );
    await tester.pumpAndSettle();

    final field = find.byKey(const ValueKey('tmdb-omdb-key'));
    expect(field, findsOneWidget);
    expect(tester.widget<TextField>(field).obscureText, isTrue);

    await tester.ensureVisible(
      find.byKey(const ValueKey('tmdb-omdb-key-toggle')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tmdb-omdb-key-toggle')));
    await tester.pump();
    expect(tester.widget<TextField>(field).obscureText, isFalse);

    const key = 'omdb-saved-key-1234';
    await tester.enterText(field, key);
    await tester.pump();

    expect(find.byKey(const ValueKey('tmdb-save')), findsNothing);
    await settleIo(tester);

    expect(state.tmdbConfig.omdbApiKey, key);
    expect(find.textContaining('omdb=****1234'), findsOneWidget);
  });

  test('redactedMdblistApiKey 只保留末 4 位且 toJson/fromJson 往返', () {
    const key = 'mdblist-secret-9876';
    final config = const TmdbConfig(mdblistApiKey: key);
    final redacted = config.redactedMdblistApiKey;

    expect(redacted, '****9876');
    expect(redacted.contains(key), isFalse);
    expect(redacted.contains('mdblist'), isFalse);

    final json = config.toJson();
    expect(json['mdblistApiKey'], key);
    expect(TmdbConfig.fromJson(json).mdblistApiKey, key);
    expect(const TmdbConfig().toJson().containsKey('mdblistApiKey'), isFalse);
  });

  testWidgets(
    'MDBList 输入框可独立输入、显隐切换、持久化、清空保存，且与 OMDb 互不覆盖',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: TmdbSettingsPage(state: state),
        ),
      );
      await tester.pumpAndSettle();

      final omdbField = find.byKey(const ValueKey('tmdb-omdb-key'));
      final mdblistField = find.byKey(const ValueKey('tmdb-mdblist-key'));
      final mdblistToggle = find.byKey(
        const ValueKey('tmdb-mdblist-key-toggle'),
      );
      expect(omdbField, findsOneWidget);
      expect(mdblistField, findsOneWidget);
      expect(mdblistToggle, findsOneWidget);

      // 位于 OMDb 输入框下方，默认密文，提示文案完整。
      expect(
        tester.getTopLeft(mdblistField).dy,
        greaterThan(tester.getTopLeft(omdbField).dy),
      );
      final mdblistWidget = tester.widget<TextField>(mdblistField);
      expect(mdblistWidget.obscureText, isTrue);
      expect(mdblistWidget.decoration?.labelText, 'MDBList API Key（可选）');
      expect(mdblistWidget.decoration?.hintText, '用于作品元数据和多平台评分，留空则不请求');
      expect(
        mdblistWidget.decoration?.helperText,
        '支持 IMDb / 烂番茄 / 爆米花 / Metacritic / Trakt / Letterboxd / MAL / RogerEbert / MDBList；同时配置 OMDb 时优先 MDBList 并由 OMDb 补缺',
      );

      // 显隐切换仅作用于 MDBList 输入框，不影响 OMDb。
      await tester.ensureVisible(mdblistToggle);
      await tester.pumpAndSettle();
      await tester.tap(mdblistToggle);
      await tester.pump();
      expect(tester.widget<TextField>(mdblistField).obscureText, isFalse);
      expect(tester.widget<TextField>(omdbField).obscureText, isTrue);
      expect(
        find.descendant(of: mdblistToggle, matching: find.text('隐藏')),
        findsOneWidget,
      );
      await tester.tap(mdblistToggle);
      await tester.pump();
      expect(tester.widget<TextField>(mdblistField).obscureText, isTrue);

      // 与 OMDb 同时配置互不覆盖，摘要行分别展示两者的脱敏掩码。
      const omdbKey = 'omdb-keep-4321';
      const mdblistKey = 'mdblist-keep-8765';
      await tester.enterText(omdbField, omdbKey);
      await tester.pump();
      await tester.enterText(mdblistField, '  $mdblistKey  ');
      await tester.pump();
      await settleIo(tester);

      expect(state.tmdbConfig.omdbApiKey, omdbKey);
      expect(state.tmdbConfig.mdblistApiKey, mdblistKey);
      expect(
        find.textContaining('omdb=****4321 mdblist=****8765'),
        findsOneWidget,
      );

      // 模拟重启：用同一配置目录重新 bootstrap，两者均持久化不丢失且回填输入框。
      final restarted = AppState(
        paths: AppPaths.resolve(
          overrides: {
            'config': p.join(temp.path, 'config'),
            'data': p.join(temp.path, 'data'),
            'cache': p.join(temp.path, 'cache'),
            'state': p.join(temp.path, 'logs'),
          },
        ),
        log: LogService(),
        androidBridgeService: fixture.FakeBridge(),
      );
      addTearDown(restarted.dispose);
      await tester.runAsync(restarted.bootstrap);
      expect(restarted.tmdbConfig.omdbApiKey, omdbKey);
      expect(restarted.tmdbConfig.mdblistApiKey, mdblistKey);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: TmdbSettingsPage(
            key: const ValueKey('tmdb-settings-restarted'),
            state: restarted,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(mdblistField).controller?.text,
        mdblistKey,
      );
      expect(
        tester.widget<TextField>(omdbField).controller?.text,
        omdbKey,
      );
      expect(
        find.textContaining('omdb=****4321 mdblist=****8765'),
        findsOneWidget,
      );

      // 清空 MDBList API Key 保存后落盘为空，同时保留 OMDb API Key。
      await tester.enterText(mdblistField, '');
      await tester.pump();
      await settleIo(tester);
      expect(restarted.tmdbConfig.mdblistApiKey, isEmpty);
      expect(restarted.tmdbConfig.omdbApiKey, omdbKey);
      expect(find.textContaining('omdb=****4321 mdblist='), findsOneWidget);
      expect(find.textContaining('mdblist=****8765'), findsNothing);

      final afterClear = AppState(
        paths: AppPaths.resolve(
          overrides: {
            'config': p.join(temp.path, 'config'),
            'data': p.join(temp.path, 'data'),
            'cache': p.join(temp.path, 'cache'),
            'state': p.join(temp.path, 'logs'),
          },
        ),
        log: LogService(),
        androidBridgeService: fixture.FakeBridge(),
      );
      addTearDown(afterClear.dispose);
      await tester.runAsync(afterClear.bootstrap);
      expect(afterClear.tmdbConfig.mdblistApiKey, isEmpty);
      expect(afterClear.tmdbConfig.omdbApiKey, omdbKey);
      expect(tester.takeException(), isNull);
    },
  );
}
