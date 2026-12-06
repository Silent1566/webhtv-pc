import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/services/mdk_player.dart';
import 'package:webhtv_pc/ui/mdk_video.dart';

final output = File(Platform.environment['MDK_SHUTDOWN_RESULT']!);
final stages = <String>[];

void record(String stage) {
  stages.add(stage);
  output.writeAsStringSync(jsonEncode({'stages': stages}));
}

Future<void> until(bool Function() ready) async {
  final clock = Stopwatch()..start();
  while (!ready()) {
    if (clock.elapsed > const Duration(seconds: 15)) {
      throw TimeoutException('local playback readiness');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<void> exercise(String fixture) async {
  for (var cycle = 0; cycle < 2; cycle++) {
    final backend = MdkPlatformPlayer();
    final player = Player(platformPlayer: backend);
    var rendered = false;
    final frames = backend.onRenderedVideoFrame.listen((_) => rendered = true);
    runApp(
      MaterialApp(
        home: SizedBox.expand(
          child: MdkVideo(player: player, backend: backend),
        ),
      ),
    );
    await backend.applyOptions(const PlayerOptions());
    await player.open(Media(fixture));
    await until(
      () =>
          rendered &&
          backend.textureId.value != null &&
          player.state.position.inMilliseconds >= 900,
    );
    record('played-$cycle');
    if (cycle == 0) {
      await windowManager.setPreventClose(true);
      await windowManager.close();
      final before = player.state.position;
      await until(() => player.state.position > before);
      record('close-cancelled');
      await windowManager.setPreventClose(false);
    }
    await player.seek(const Duration(seconds: 3));
    await until(() => player.state.position.inMilliseconds >= 3000);
    record('seeked-$cycle');
    runApp(const MaterialApp(home: SizedBox.expand()));
    await WidgetsBinding.instance.endOfFrame;
    await frames.cancel();
    await player.dispose();
    record('disposed-$cycle');
  }
}

Future<void> main() async {
  if (!Platform.isLinux ||
      !kProfileMode ||
      Platform.environment['MDK_SHUTDOWN_OPT_IN'] != '1') {
    throw StateError('Linux profile shutdown probe requires explicit opt in');
  }
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await windowManager.ensureInitialized();
  await windowManager.setSize(const Size(640, 360));
  await windowManager.show();
  runApp(const MaterialApp(home: SizedBox.expand()));
  await WidgetsBinding.instance.endOfFrame;
  record('mounted');
  try {
    final fixture = Platform.environment['MDK_SHUTDOWN_FIXTURE'];
    if (fixture != null) {
      if (!File(fixture).existsSync()) {
        throw StateError('local fixture missing');
      }
      await exercise(fixture);
    }
    record('closing');
  } catch (_) {
    record('failed');
  }
  await windowManager.close();
}
