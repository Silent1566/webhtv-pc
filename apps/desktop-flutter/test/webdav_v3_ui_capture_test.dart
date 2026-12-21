import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/state/webdav_sync_state.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tokens.dart';
import 'package:webhtv_pc/ui/webdav_sync_section.dart';

import 'support/webdav_state_fixture.dart';
import 'support/test_fonts.dart';

const _captureKey = ValueKey('webdav-v3-ui-capture');
const _captureDirectory = '/var/tmp/webhtv-migration-batch2/webdav-ui';
const _passwordProbe = 'x123';
const _passphraseProbe = 'y456';

final _captureEnabled = Platform.environment['WEBHTV_CAPTURE_WEBDAV_UI'] == '1';

void main() {
  setUpAll(() async {
    if (!_captureEnabled) return;
    await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
    await loadFixtureFonts(cjkFamily: 'Roboto');
  });

  testWidgets(
    'PC v2 and v3 settings stay usable at narrow and desktop sizes in both themes',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('webdav-v3-ui-');
      final credentials = MemoryCredentials();
      var transportCreations = 0;
      final paths = isolatedWebDavPaths(dir);
      final state = WebDavSyncState(
        settingsPath: paths.settingsPath,
        journalFile: File('${paths.dataDir}/journal'),
        database: () => null,
        credentialStore: credentials,
        transportFactory: (_, _, _) {
          transportCreations++;
          throw StateError('Unexpected network access in UI-only test');
        },
      );
      addTearDown(() {
        state.dispose();
        dir.deleteSync(recursive: true);
      });
      await state.load();
      expect(
        await state.saveConfiguration(
          endpointUrl: 'https://cloud.example/dav/',
          username: 'fixture-user',
          password: 'z789',
        ),
        isTrue,
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 1050);
      addTearDown(tester.view.reset);

      await _pumpSettings(tester, state, Brightness.light);
      if (_captureEnabled) {
        await _capture(tester, 'pc-v2-plain-light-desktop-after.png');
      }
      final modes = <(WebDavProtocolMode, String)>[
        (WebDavProtocolMode.v2Plain, 'pc-v2-plain'),
        (WebDavProtocolMode.v3Plain, 'android-v3-plain'),
        (WebDavProtocolMode.v3Encrypted, 'android-v3-encrypted'),
      ];
      final viewports = <(String, Size)>[
        ('desktop', const Size(1440, 1050)),
        ('narrow', const Size(390, 844)),
      ];
      final brightnesses = <Brightness>[Brightness.light, Brightness.dark];

      for (final (mode, modeName) in modes) {
        await _selectMode(tester, mode);
        if (!mode.isEncrypted) {
          expect(state.configuration.protocolMode, mode);
        }

        for (final brightness in brightnesses) {
          for (final (viewportName, size) in viewports) {
            tester.view.physicalSize = size;
            await _pumpSettings(tester, state, brightness);

            final protocolPicker = tester
                .widget<DropdownButtonFormField<WebDavProtocolMode>>(
                  find.byKey(const ValueKey('webdav-protocol-mode')),
                );
            expect(protocolPicker.initialValue, mode);

            final v3Warning = find.byKey(
              const ValueKey('webdav-v3-dataset-warning'),
            );
            expect(
              v3Warning,
              mode.isV3 ? findsOneWidget : findsNothing,
              reason: '$modeName on $viewportName in $brightness theme',
            );
            final passphraseField = find.byKey(
              const ValueKey('webdav-encryption-passphrase'),
            );
            expect(
              passphraseField,
              mode.isEncrypted ? findsOneWidget : findsNothing,
            );

            final endpoint = find.byKey(const ValueKey('webdav-endpoint'));
            if (mode.isV3) {
              expect(
                tester.widget<TextField>(endpoint).controller!.text,
                'https://cloud.example/dav/',
              );
              expect(find.text('收藏列表，含删除记录'), findsNothing);
            }
            final preceding = mode.isEncrypted
                ? passphraseField
                : mode.isV3
                ? v3Warning
                : find.byKey(const ValueKey('webdav-protocol-mode'));
            expect(
              tester.getTopLeft(endpoint).dy -
                  tester.getBottomLeft(preceding).dy,
              greaterThanOrEqualTo(AppSpace.md),
              reason: 'The floating URL label needs space above the field.',
            );

            final preferences = tester.widget<CheckboxListTile>(
              find.byKey(const ValueKey('webdav-scope-preferences')),
            );
            expect(preferences.onChanged == null, mode.isV3);
            if (mode.isV3) {
              expect(preferences.value, isFalse);
            }

            if (mode.isEncrypted) {
              await tester.ensureVisible(passphraseField);
              await tester.enterText(passphraseField, _passphraseProbe);
              expect(
                tester.widget<TextField>(passphraseField).obscureText,
                isTrue,
              );
            }

            final passwordField = find.byKey(const ValueKey('webdav-password'));
            await tester.ensureVisible(passwordField);
            await tester.enterText(passwordField, _passwordProbe);
            final password = tester.widget<TextField>(passwordField);
            expect(password.obscureText, isTrue);
            expect(password.controller!.text, _passwordProbe);
            if (mode.isEncrypted) {
              await tester.pump(const Duration(milliseconds: 650));
              await tester.pumpAndSettle();
              expect(state.configuration.protocolMode, mode);
              expect(credentials.value?.encryptionPassphrase, _passphraseProbe);
            }

            expect(
              tester.takeException(),
              isNull,
              reason: '$modeName overflows at $size in $brightness theme',
            );

            if (_captureEnabled) {
              await tester.ensureVisible(
                find.byKey(const ValueKey('webdav-protocol-mode')),
              );
              await tester.pumpAndSettle();
              await _capture(
                tester,
                '$modeName-${brightness.name}-$viewportName.png',
              );
            }
          }
        }
      }

      expect(
        transportCreations,
        0,
        reason: 'The settings UI must not construct a transport.',
      );
    },
  );
}

Future<void> _selectMode(WidgetTester tester, WebDavProtocolMode mode) async {
  final picker = find.byKey(const ValueKey('webdav-protocol-mode'));
  final current = tester.widget<DropdownButtonFormField<WebDavProtocolMode>>(
    picker,
  );
  if (current.initialValue == mode) return;

  await tester.ensureVisible(picker);
  await tester.pumpAndSettle();
  await tester.tap(picker);
  await tester.pumpAndSettle();
  await tester.tap(find.text(mode.label).last);
  await tester.pumpAndSettle();
}

Future<void> _pumpSettings(
  WidgetTester tester,
  WebDavSyncState state,
  Brightness brightness,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: _captureTheme(brightness),
      builder: (_, child) => RepaintBoundary(key: _captureKey, child: child!),
      home: WebDavSettingsPage(state),
    ),
  );
  await tester.pumpAndSettle();
}

ThemeData _captureTheme(Brightness brightness) {
  final theme = buildAppTheme(brightness);
  return _captureEnabled
      ? theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'Noto Sans CJK SC'),
        )
      : theme;
}

Future<void> _capture(WidgetTester tester, String filename) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('Failed to encode $filename');
      final directory = Directory(_captureDirectory);
      await directory.create(recursive: true);
      await File('${directory.path}/$filename')
          .writeAsBytes(data.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
