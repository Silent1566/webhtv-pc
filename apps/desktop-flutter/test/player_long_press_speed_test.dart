import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/anime4k.dart';
import 'package:webhtv_pc/ui/player_context_menu.dart';
import 'package:webhtv_pc/ui/player_page.dart';

import 'player_core_switch_test.dart' show SwitchFixture;
import 'player_speed_restore_test.dart' show RateMedia;

void main() {
  testWidgets('右键切换实时超分后左键点画面只关闭菜单，保持原倍速', (tester) async {
    final fixture = SwitchFixture()..configure = (core) => RateMedia(core, []);
    await fixture.pump(tester);
    final controller = fixture.controller(tester);
    final media = fixture.media.single as RateMedia;
    await controller.setRate(1.5);
    media.rates.clear();
    final menu = find.byType(PlayerContextMenu);
    await tester.tapAt(
      const Offset(300, 260),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await fixture.settle(tester);
    for (final label in ['设置', '播放参数', 'Anime4K 实时超分', '性能']) {
      final row = find.descendant(of: menu, matching: find.text(label)).first;
      await tester.ensureVisible(row);
      await tester.pump();
      await tester.tap(row, kind: PointerDeviceKind.mouse);
      await fixture.settle(tester);
    }
    expect(fixture.state.playerOptions.anime4k, Anime4kPreset.performance);
    expect(menu, findsOneWidget);
    expect(media.rates, isEmpty);
    await tester.tapAt(const Offset(90, 320), kind: PointerDeviceKind.mouse);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await fixture.settle(tester);
    expect(menu, findsNothing);
    expect(controller.rate, 1.5);
    expect(media.state.rate, 1.5);
    expect(media.rates, isEmpty);
    await fixture.close(tester);
  });

  testWidgets('菜单关闭后同一鼠标已松开却只收到悬停，不应启动长按倍速', (tester) async {
    final fixture = SwitchFixture()..configure = (core) => RateMedia(core, []);
    await fixture.pump(tester);
    final controller = fixture.controller(tester);
    await controller.setRate(1.5);
    const point = Offset(400, 300);
    await tester.tapAt(
      point,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await fixture.settle(tester);
    tester
        .widget<PlayerContextMenu>(find.byType(PlayerContextMenu))
        .onDismiss();
    await tester.pump();
    // Windows 吞掉激活点击后，带左键的移动和松开可能被转为 down、hover。
    final mouse = TestPointer(42, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.down(point));
    await tester.pump(const Duration(milliseconds: 30));
    await tester.sendEventToBinding(
      PointerHoverEvent(
        kind: PointerDeviceKind.mouse,
        device: mouse.device,
        position: point + const Offset(1, 0),
      ),
    );
    await tester.pump(kLongPressTimeout);
    await fixture.settle(tester);
    expect(controller.rate, 1.5);
    expect(fixture.media.single.state.rate, 1.5);
    await fixture.close(tester);
  });

  testWidgets('同一鼠标恢复悬停时结束残留加速，下一次长按仍可用', (tester) async {
    final fixture = SwitchFixture()..configure = (core) => RateMedia(core, []);
    await fixture.pump(tester);
    final controller = fixture.controller(tester);
    await controller.setRate(1.5);
    const point = Offset(400, 300);
    final mouse = TestPointer(42, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.down(point));
    await tester.pump(kLongPressTimeout);
    await fixture.settle(tester);
    expect(controller.rate, 3);
    Future<void> hover(int device) async {
      await tester.sendEventToBinding(
        PointerHoverEvent(
          kind: PointerDeviceKind.mouse,
          device: device,
          position: point + const Offset(1, 0),
        ),
      );
      await fixture.settle(tester);
    }

    await hover(mouse.device + 1);
    expect(controller.rate, 3);
    await hover(mouse.device);
    expect(controller.rate, 1.5);
    expect(fixture.media.single.state.rate, 1.5);
    final fresh = await tester.startGesture(
      point,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(kLongPressTimeout);
    await fixture.settle(tester);
    expect(controller.rate, 3);
    await fresh.up();
    await fixture.settle(tester);
    expect(controller.rate, 1.5);
    await fixture.close(tester);
  });

  for (final speed in [3.0, 2.5]) {
    testWidgets('长按使用当前设置 $speed×，松开实际恢复用户倍率', (tester) async {
      final fixture = SwitchFixture()
        ..configure = (core) => RateMedia(core, []);
      await fixture.pump(tester);
      final controller = fixture.controller(tester);
      await controller.setRate(1.5);
      if (speed != 3) {
        await tester.runAsync(
          () => fixture.state.setPlayerOptions(
            fixture.state.playerOptions.copyWith(longPressSpeed: speed),
          ),
        );
      }
      final gesture = await tester.startGesture(
        const Offset(400, 300),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await fixture.settle(tester);
      expect(
        debugLastGestureSpeed(
          tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
        ),
        speed,
      );
      expect(controller.rate, speed);
      expect(fixture.media.single.state.rate, speed);
      await gesture.up();
      await fixture.settle(tester);
      expect(controller.rate, 1.5);
      expect(fixture.media.single.state.rate, 1.5);
      expect(tester.takeException(), isNull);
      await fixture.close(tester);
    });
  }
}
