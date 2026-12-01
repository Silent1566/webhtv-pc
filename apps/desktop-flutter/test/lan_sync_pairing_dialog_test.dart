import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/lan_sync_pairing_dialog.dart';

const fingerprint =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  testWidgets(
    'pair is disabled until full fingerprint is acknowledged and code is exact',
    (tester) async {
      var pairs = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<bool>(
                context: context,
                builder: (_) => LanSyncPairingDialog(
                  targetName: 'APK',
                  probeFingerprint: () async => fingerprint,
                  pair: (_, _) async {
                    pairs++;
                  },
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text(fingerprint), findsOneWidget);
      expect(
        tester
            .widget<SelectableText>(
              find.byKey(const ValueKey('lan-sync-fingerprint')),
            )
            .data,
        fingerprint,
      );
      final pairButton = find.byKey(const ValueKey('lan-sync-pair'));
      expect(tester.widget<FilledButton>(pairButton).onPressed, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('lan-sync-code')),
        '1234567',
      );
      await tester.tap(find.byKey(const ValueKey('lan-sync-confirm')));
      await tester.pump();
      expect(tester.widget<FilledButton>(pairButton).onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('lan-sync-confirm')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('lan-sync-code')),
        '12345678',
      );
      expect(tester.widget<FilledButton>(pairButton).onPressed, isNull);
      await tester.tap(pairButton);
      await tester.pump();
      expect(pairs, 0);
      await tester.tap(find.byKey(const ValueKey('lan-sync-confirm')));
      await tester.pump();
      await tester.tap(pairButton);
      await tester.pumpAndSettle();
      expect(pairs, 1);
    },
  );

  testWidgets('cancel and dispose never pair or revive dialog', (tester) async {
    var finishProbe = false;
    var pairs = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<bool>(
              context: context,
              builder: (_) => LanSyncPairingDialog(
                targetName: 'APK',
                probeFingerprint: () async {
                  while (!finishProbe) {
                    await Future<void>.delayed(const Duration(milliseconds: 1));
                  }
                  return fingerprint;
                },
                pair: (_, _) async {
                  pairs++;
                },
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('lan-sync-cancel')));
    await tester.pumpAndSettle();
    finishProbe = true;
    await tester.pump(const Duration(milliseconds: 5));
    expect(pairs, 0);
    expect(find.byType(LanSyncPairingDialog), findsNothing);
  });
  testWidgets('cancel while pair is in flight cannot resume original push', (
    tester,
  ) async {
    final completePair = Completer<void>();
    var sends = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final paired = await showDialog<bool>(
                context: context,
                builder: (_) => LanSyncPairingDialog(
                  targetName: 'APK',
                  probeFingerprint: () async => fingerprint,
                  pair: (_, _) => completePair.future,
                ),
              );
              if (context.mounted && paired == true) sends++;
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('lan-sync-code')),
      '12345678',
    );
    await tester.tap(find.byKey(const ValueKey('lan-sync-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('lan-sync-pair')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('lan-sync-cancel')));
    await tester.pumpAndSettle();
    completePair.complete();
    await tester.pumpAndSettle();
    expect(sends, 0);
    expect(find.byType(LanSyncPairingDialog), findsNothing);
  });

  testWidgets('failed pairing is visibly retryable and never reports success', (
    tester,
  ) async {
    var attempts = 0;
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showDialog<bool>(
                context: context,
                builder: (_) => LanSyncPairingDialog(
                  targetName: 'APK',
                  probeFingerprint: () async => fingerprint,
                  pair: (_, _) async {
                    attempts++;
                    throw StateError('denied');
                  },
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('lan-sync-code')),
      '12345678',
    );
    await tester.tap(find.byKey(const ValueKey('lan-sync-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('lan-sync-pair')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lan-sync-pair-error')), findsOneWidget);
    expect(result, isNull);
    expect(attempts, 1);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('lan-sync-pair')))
          .onPressed,
      isNotNull,
    );
  });
  testWidgets('600x500 scaled pairing content scrolls without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(600, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const captureKey = ValueKey('lan-sync-layout-capture');
    String? evidenceFont;
    // Optional local font makes the evidence PNG readable; no test fixture depends on it.
    await tester.runAsync(() async {
      final font = File('C:/Windows/Fonts/msyh.ttc');
      if (Platform.isWindows && await font.exists()) {
        final loader = FontLoader('LanSyncEvidence');
        loader.addFont(
          Future<ByteData>.value(
            ByteData.sublistView(await font.readAsBytes()),
          ),
        );
        await loader.load();
        evidenceFont = 'LanSyncEvidence';
      }
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: captureKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.light().copyWith(
            textTheme: ThemeData.light().textTheme.apply(
              fontFamily: evidenceFont,
            ),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<bool>(
                context: context,
                builder: (_) => LanSyncPairingDialog(
                  targetName: 'APK',
                  probeFingerprint: () async => fingerprint,
                  pair: (_, _) async {},
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('lan-sync-fingerprint')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('lan-sync-code')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('lan-sync-code')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('lan-sync-cancel')).hitTestable(),
      findsOneWidget,
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(captureKey),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final output = File(
        '../../.local/lan-sync-01/pairing-after-600x500-scale1.6.png',
      );
      await output.parent.create(recursive: true);
      await output.writeAsBytes(png!.buffer.asUint8List());
      image.dispose();
    });
  });
}
