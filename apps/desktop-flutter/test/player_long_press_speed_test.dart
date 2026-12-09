import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/player_page.dart';

import 'player_core_switch_test.dart' show SwitchFixture;
import 'player_speed_restore_test.dart' show RateMedia;

void main() {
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
