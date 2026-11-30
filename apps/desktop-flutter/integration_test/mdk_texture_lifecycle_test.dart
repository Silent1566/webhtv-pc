import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/services/mdk_player.dart';
import 'package:webhtv_pc/ui/mdk_video.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('replacement renders the new video pixels at the new size', (
    tester,
  ) async {
    final fixtures = Directory('../../.local/mdk-seek-fixtures');
    final adapter = MdkPlatformPlayer();
    final player = Player(platformPlayer: adapter);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await adapter.dispose();
    });
    await adapter.applyOptions(const PlayerOptions(hardwareDecoding: false));
    final boundary = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: boundary,
          child: MdkVideo(player: player, backend: adapter),
        ),
      ),
    );
    for (final (label, size, channel) in [
      ('red', const Size(320, 180), 0),
      ('green', const Size(480, 200), 1),
    ]) {
      final media = File('${fixtures.path}/$label.mp4');
      expect(
        media.existsSync(),
        isTrue,
        reason: 'Run scripts/generate_mdk_seek_fixture.ps1',
      );
      await adapter.open(Media(media.absolute.path));
      final watch = Stopwatch()..start();
      while (watch.elapsed < const Duration(seconds: 3) &&
          (adapter.state.position < const Duration(milliseconds: 550) ||
              adapter.textureId.value == null)) {
        await tester.pump(const Duration(milliseconds: 30));
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 0.5);
      final path = Platform.environment['MDK_RENDER_CAPTURE_DIR'];
      if (path != null) {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        if (png != null) {
          await Directory(path).create(recursive: true);
          await File('$path/$label.png').writeAsBytes(png.buffer.asUint8List());
        }
      }
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final pixel = ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
      final observed = List.generate(3, (i) => rgba!.getUint8(pixel + i));
      image.dispose();
      expect(adapter.state.position.inMilliseconds, greaterThan(500));
      expect(
        observed[channel],
        greaterThan(170),
        reason: 'Expected $label video, got RGB $observed',
      );
      expect(observed[(channel + 1) % 3], lessThan(50));
      expect(adapter.videoSize.value, size);
    }
  });
}
