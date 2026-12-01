import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/spider_router.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';

// Hold only the scheduling seam; projection, preparation and notifications are real.
class _HeldAvailabilityState extends AppState {
  _HeldAvailabilityState(AppPaths paths)
    : super(paths: paths, log: MemoryOnlyLogService());

  final ioZone = Zone.current;
  final release = Completer<void>();
  Future<void>? preparation;
  int starts = 0;
  bool ready = false;

  @override
  List<SiteListItem> get siteItems => [
    for (final item in super.siteItems)
      SiteListItem(
        site: item.site,
        availability: ready
            ? const SiteAvailability(available: true, runtimeName: 'fixture')
            : const SiteAvailability.preparing(runtimeName: 'fixture'),
      ),
  ];

  @override
  Future<void> prepareSiteAvailabilityInBackground() {
    starts++;
    final active = preparation;
    if (active != null) return active;
    final future = ioZone.run(() async {
      await release.future;
      await super.prepareSiteAvailabilityInBackground();
      ready = true;
      notifyListeners();
    });
    preparation = future;
    return future;
  }

  @override
  Future<void> loadHome(Site site) async {}
}

SiteListItem _item(String key, {bool ready = true}) => SiteListItem(
  site: Site(key: key, name: '$key[盘]', type: 3, api: 'fixture:$key'),
  availability: ready
      ? const SiteAvailability(available: true, runtimeName: 'fixture')
      : const SiteAvailability.preparing(runtimeName: 'fixture'),
);

Finder _row(String key) => find.byKey(ValueKey('site-option-$key'));

void main() {
  testWidgets(
    'didUpdateWidget refreshes readiness and returns the latest Site',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final items = ValueNotifier([_item('pending', ready: false)]);
      addTearDown(items.dispose);
      Site? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await showDialog<Site>(
                  context: context,
                  builder: (_) => ValueListenableBuilder<List<SiteListItem>>(
                    valueListenable: items,
                    builder: (_, latest, _) => SitePickerDialog(
                      items: latest,
                      log: MemoryOnlyLogService(),
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final dialogState = tester.state(find.byType(SitePickerDialog));
      expect(tester.widget<ListTile>(_row('pending')).enabled, isFalse);
      await tester.tap(_row('pending'));
      await tester.pump();
      expect(selected, isNull);
      final ready = _item('pending');
      items.value = [ready];
      await tester.pump();
      expect(tester.state(find.byType(SitePickerDialog)), same(dialogState));
      expect(tester.widget<ListTile>(_row('pending')).enabled, isTrue);
      await tester.tap(_row('pending'));
      await tester.pumpAndSettle();
      expect(selected, same(ready.site));
    },
  );

  group('actual shell picker route', () {
    late Directory temp;
    late _HeldAvailabilityState state;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('site-picker-readiness-');
      state = _HeldAvailabilityState(
        AppPaths.resolve(
          overrides: {
            'config': temp.path,
            'data': temp.path,
            'cache': '${temp.path}/cache',
            'state': '${temp.path}/logs',
          },
        ),
      );
      await bootstrapWithoutExternalMeta(state);
      await File('${temp.path}/usage-boundary-accepted').writeAsString('test');
      state.debugDirectProbeOverride = (_) async => {};
      expect(
        await state.importConfig(
          jsonEncode({
            'sites': [
              {
                'key': 'pending',
                'name': '待准备站点',
                'type': 3,
                'api': 'http://127.0.0.1:19999/spider/pending',
              },
            ],
          }),
        ),
        isTrue,
      );
    });
    tearDown(() async {
      if (!state.release.isCompleted) state.release.complete();
      await state.preparation;
      state.dispose();
      await state.pythonEnvironmentIdle;
      await temp.delete(recursive: true);
    });

    testWidgets(
      'first open becomes selectable after real async preparation notification',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            home: AppShell(state: state, startup: const StartupArguments()),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pump();
        expect(
          state.starts,
          0,
          reason: 'Home must not start full-site preflight',
        );
        expect(state.siteItems.single.availability.preparing, isTrue);
        await tester.tap(find.widgetWithIcon(TextButton, Icons.dns_outlined));
        await tester.pumpAndSettle();
        final dialogState = tester.state(find.byType(SitePickerDialog));
        expect(tester.widget<ListTile>(_row('pending')).enabled, isFalse);
        await tester.tap(_row('pending'));
        await tester.pump();
        expect(find.byType(SitePickerDialog), findsOneWidget);
        await tester.runAsync(() async {
          state.release.complete();
          await state.preparation;
        });
        await tester.pump();
        expect(state.siteItems.single.availability.available, isTrue);
        expect(tester.state(find.byType(SitePickerDialog)), same(dialogState));
        expect(tester.widget<ListTile>(_row('pending')).enabled, isTrue);
        await tester.tap(_row('pending'));
        await tester.pumpAndSettle();
        expect(find.byType(SitePickerDialog), findsNothing);
        expect(state.selectedSite?.key, 'pending');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
