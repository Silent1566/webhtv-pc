import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';
import 'package:webhtv_pc/core/image_user_agent.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart' show installImageCacheBudget;
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/image_header_scope.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/mdk_video.dart';
import 'package:webhtv_pc/services/mdk_player.dart';
import 'package:webhtv_pc/ui/player_overlay.dart';
import 'package:webhtv_pc/ui/playback_resume.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/poster_image.dart';

import 'seek_observation.dart';

final output = Directory(Platform.environment['PROBE_OUTPUT']!);
final surface = GlobalKey();
final screen = ValueNotifier<Widget>(const SizedBox());
final frames = <Map<String, Object?>>[];
final phases = <Map<String, Object?>>[];
final events = <Map<String, Object?>>[];
final media = <Map<String, Object?>>[];
late AppState app;
int now() => developer.Timeline.now;
Future<void> delay(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
void save() {
  File('${output.path}/raw.json').writeAsStringSync(
    jsonEncode({
      'frames': frames,
      'phases': phases,
      'events': events,
      'media': media,
    }),
  );
}

Iterable<Element> elements() sync* {
  final root = surface.currentContext as Element?;
  if (root == null) return;
  final found = <Element>[];
  void visit(Element e) {
    found.add(e);
    e.visitChildren(visit);
  }

  visit(root);
  yield* found;
}

List<T> widgets<T extends Widget>() =>
    elements().map((e) => e.widget).whereType<T>().toList();
int decodedPosters() => elements().where((e) {
  if (e.widget is! PosterImage) return false;
  bool hasDecoded(Element child) {
    if (child is RenderObjectElement &&
        child.renderObject is RenderImage &&
        (child.renderObject as RenderImage).image != null) {
      return true;
    }
    var decoded = false;
    child.visitChildren((e) {
      if (!decoded) decoded = hasDecoded(e);
    });
    return decoded;
  }

  return hasDecoded(e);
}).length;

Future<void> capture(String name) async {
  try {
    final boundary =
        surface.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data != null) {
      await File('${output.path}/$name.png')
          .writeAsBytes(data.buffer.asUint8List());
    }
    image.dispose();
  } catch (_) {
    events.add({'stage': 'mount', 'result': 'failed'});
  }
}

Future<T?> phase<T>(
  String scene,
  String action,
  int iteration,
  Future<T> Function() work, {
  String? sample,
}) async {
  final p = <String, Object?>{
    'scene': scene,
    'action': action,
    'iteration': iteration,
    'kind': iteration < 0 ? 'warmup' : 'measured',
    'start_us': now(),
    'result': 'ok',
    'sample': ?sample,
  };
  phases.add(p);
  try {
    return await work();
  } on TimeoutException {
    p['result'] = 'timeout';
    return null;
  } catch (error, stack) {
    File('${output.path}/exceptions.log').writeAsStringSync(
      '$scene/$action: $error\n$stack\n',
      mode: FileMode.append,
    );
    p['result'] = 'failed';
    return null;
  } finally {
    p['end_us'] = now();
    save();
  }
}

Future<void> mount(Widget page, {bool observe = false}) async {
  final start = now();
  screen.value = page;
  await WidgetsBinding.instance.endOfFrame;
  if (observe) phases.last['dart_end_of_frame_us'] = now() - start;
  await delay(1500);
}

Future<void> library(String scene, Widget Function() page) async {
  for (int i = -2; i < 7; i++) {
    await mount(const SizedBox());
    await phase(scene, 'mount', i, () async {
      await mount(page(), observe: true);
      phases.last['decoded_posters'] = decodedPosters();
      phases.last['loaded_items'] = scene == 'history'
          ? app.historyGroups().length
          : app.favorites().length;
      phases.last['rendered_images'] = widgets<RawImage>().length;
    });
    if (i == 0) await capture(scene);
    await scroll(scene, i);
    await phase(scene, 'search', i, () async {
      final fields = widgets<TextField>()
          .where((f) => f.onChanged != null)
          .toList();
      if (fields.isEmpty) {
        phases.last['result'] = 'not_applicable';
        return;
      }
      final items = app.recentHistory(limit: 1, sourceKey: '');
      final query = items.isEmpty
          ? 'x'
          : items.first.vodName.characters.take(2).toString();
      final actionStartsearch = now();
      fields.first.controller?.text = query;
      fields.first.onChanged!(query);
      await WidgetsBinding.instance.endOfFrame;
      phases.last['search_dart_end_of_frame_us'] = now() - actionStartsearch;
      await delay(700);
      phases.last['decoded_posters'] = decodedPosters();
      final actionStartclear = now();
      fields.first.controller?.clear();
      fields.first.onChanged!('');
      await WidgetsBinding.instance.endOfFrame;
      phases.last['clear_dart_end_of_frame_us'] = now() - actionStartclear;
      await delay(300);
    });
  }
}

Future<void> scroll(String scene, int i) async {
  await phase(scene, 'scroll', i, () async {
    final scrolls = elements()
        .whereType<StatefulElement>()
        .map((e) => e.state)
        .whereType<ScrollableState>()
        .where(
          (s) =>
              s.position.hasContentDimensions &&
              s.position.axis == Axis.vertical,
        )
        .toList();
    scrolls.sort(
      (a, b) =>
          b.position.maxScrollExtent.compareTo(a.position.maxScrollExtent),
    );
    phases.last['max_extent'] =
        scrolls.firstOrNull?.position.maxScrollExtent ?? 0;
    phases.last['poster_widgets'] = widgets<PosterImage>().length;
    if (scrolls.isEmpty || scrolls.first.position.maxScrollExtent <= 0) {
      phases.last['result'] = 'not_applicable';
      return;
    }
    final p = scrolls.first.position;
    phases.last['max_extent'] = p.maxScrollExtent;
    phases.last['start_offset'] = p.pixels;
    final target = (p.pixels + 1200).clamp(
      p.minScrollExtent,
      p.maxScrollExtent,
    );
    await p.animateTo(
      target,
      duration: const Duration(milliseconds: 1400),
      curve: Curves.linear,
    );
    phases.last['end_offset'] = p.pixels;
    phases.last['poster_widgets_after'] = widgets<PosterImage>().length;
    phases.last['decoded_posters'] = decodedPosters();
  });
}

Future<void> browse() async {
  final site = app.selectedSite;
  if (site == null) {
    events.add({'scene': 'browse', 'result': 'no_context'});
    return;
  }
  // Android and executable sidecar sources are not started by this probe.
  final active = app.configs.where((r) => r.isActive).firstOrNull;
  if ((active != null && app.androidExecutionForRecord(active) != null) ||
      ![0, 1, 4].contains(site.type)) {
    events.add({'scene': 'browse', 'result': 'dependency_unavailable'});
    return;
  }
  await phase('browse', 'resolve', 0, () async {
    await app.selectSite(site).timeout(const Duration(seconds: 30));
  });
  for (var i = -2; i < 7; i++) {
    await mount(const SizedBox());
    await phase('browse', 'mount', i, () async {
      await mount(BrowsePage(state: app), observe: true);
      final categorySelected = app.selectedTypeId != null;
      final listing = categorySelected ? app.categoryResult : app.homeResult;
      phases.last['category_selected'] = categorySelected;
      phases.last['loaded_items'] = listing?.list.length ?? 0;
      phases.last['poster_widgets'] = widgets<PosterImage>().length;
      phases.last['decoded_posters'] = decodedPosters();
      phases.last['service_error'] = app.lastError != null;
      if (listing == null || listing.list.isEmpty || app.lastError != null) {
        phases.last['result'] = 'no_result';
      }
    });
    if (i == 0) await capture('browse');
    await scroll('browse', i);
  }
}

Future<PlaybackRequest?> resolve(
  PlaybackHistory item,
  String alias,
  int iteration,
) async {
  return phase<PlaybackRequest?>('playback', 'resolve', iteration, () async {
    final c = app.playbackContextFor(item.sourceKey);
    if (c == null) {
      phases.last['result'] = 'no_context';
      return null;
    }
    final site = c.siteByKey(item.siteKey);
    if (site == null) {
      phases.last['result'] = 'no_context';
      return null;
    }
    if (app.androidExecutionForRecord(c.record) != null ||
        ![0, 1, 4].contains(site.type)) {
      phases.last['result'] = 'dependency_unavailable';
      return null;
    }
    final target = restoreHistoryPlaybackTarget(item.episodeId);
    final linesFuture = prefetchFolderPlayLines(
      app,
      item,
      sourceKey: c.sourceKey,
    );
    final d = await app
        .resolvePlaybackForSource(
          sourceKey: c.sourceKey,
          siteKey: item.siteKey,
          episodeTarget: target,
          flag: item.flag,
          vodId: item.vodId,
        )
        .timeout(const Duration(seconds: 25));
    if (d?.url == null) {
      phases.last['result'] = 'no_result';
      return null;
    }
    final lines = await linesFuture;
    return PlaybackRequest(
      url: d!.url!,
      headers: d.headers?.asRequestHeaders ?? const {},
      title: item.vodName,
      siteKey: item.siteKey,
      vodId: item.vodId,
      vodName: item.vodName,
      episodeName: item.episodeName,
      episodeTarget: target,
      qualities: d.qualities,
      qualityIndex: d.qualityIndex,
      parseSources: d.parseSources,
      parseSource: d.parseSource,
      flag: lines?.flag ?? item.flag,
      playbackFlag: lines?.playbackFlag,
      episodeIndex: lines?.episodeIndex ?? 0,
      playLines: lines?.lines ?? const [],
      lineRoutes: lines?.routes ?? const {},
      startPosition: Duration(milliseconds: item.positionMs),
      vodPic: item.vodPic,
      subtitles: d.subs,
      danmaku: d.danmaku,
      subtitleHeaders: d.assetHeaders?.asRequestHeaders ?? const {},
      sourceKey: c.sourceKey,
    );
  }, sample: alias);
}

Future<bool> playback(PlaybackHistory item, String alias, int iteration) async {
  final request = await resolve(item, alias, iteration);
  if (request == null) return false;
  Player? player;
  final subs = <StreamSubscription<dynamic>>[];
  var position = Duration.zero;
  int advances = 0;
  SeekObservation? seek;
  await phase('playback', 'mount', iteration, () async {
    await mount(PlayerPage(state: app, request: request), observe: true);
    final deadline = now() + 15000000;
    while ((widgets<Video>().isEmpty && widgets<MdkVideo>().isEmpty) &&
        now() < deadline) {
      await delay(100);
    }
    if (widgets<Video>().isEmpty && widgets<MdkVideo>().isEmpty) {
      phases.last['result'] = 'no_video';
      return;
    }
    player =
        widgets<MdkVideo>().firstOrNull?.player ??
        widgets<Video>().first.controller.player;
    position = player!.state.position;
    void event(String kind, Object value) {
      media.add({
        'sample': alias,
        'iteration': iteration,
        't_us': now(),
        kind: value,
      });
    }

    subs.add(
      player!.stream.position.listen((p) {
        if (p > position) advances++;
        position = p;
        final t = now();
        media.add({
          'sample': alias,
          'iteration': iteration,
          't_us': t,
          'position_ms': p.inMilliseconds,
        });
        seek?.observe(p.inMilliseconds, t);
      }),
    );
    subs.add(player!.stream.buffering.listen((v) => event('buffering', v)));
    subs.add(
      player!.stream.buffer.listen((v) => event('buffer_ms', v.inMilliseconds)),
    );
    subs.add(
      player!.stream.error.listen((message) {
        event('error_text', message);
      }),
    );
    final start = now();
    while (advances < 2 && now() - start < 15000000) {
      await delay(100);
    }
    phases.last['progress_proxy_us'] = advances >= 2 ? now() - start : null;
    phases.last['width'] = player!.state.width;
    phases.last['height'] = player!.state.height;
    phases.last['duration_ms'] = player!.state.duration.inMilliseconds;
    phases.last['backend'] = player!.platform is NativePlayer
        ? 'mpv'
        : player!.platform is MdkPlatformPlayer
        ? 'mdk'
        : 'unavailable';
    if (advances < 2) phases.last['result'] = 'no_progress';
  }, sample: alias);
  if (player == null || advances < 2) {
    for (final s in subs) {
      await s.cancel();
    }
    await mount(const SizedBox());
    return false;
  }
  try {
    final native = player!.platform;
    if (native is MdkPlatformPlayer) {
      subs.add(
        native.onRenderedVideoFrame.listen((_) {
          media.add({
            'sample': alias,
            'iteration': iteration,
            't_us': now(),
            'rendered_first_frame_event': true,
          });
        }),
      );
    }
    if (native is NativePlayer) {
      for (final key in [
        'video-dec-params',
        'video-codec',
        'hwdec-current',
        'vo',
        'frame-drop-count',
        'decoder-frame-drop-count',
      ]) {
        try {
          final value = await native
              .getProperty(key)
              .timeout(const Duration(seconds: 1));
          media.add({
            'sample': alias,
            'iteration': iteration,
            't_us': now(),
            'property': key,
            'value': value.isEmpty ? null : value,
          });
        } catch (_) {
          media.add({'sample': alias, 'property': key, 'value': null});
        }
      }
    }
    await phase('playback', 'playback', iteration, () async {
      final initial = position.inMilliseconds;
      final count = advances;
      phases.last['initial_buffering'] = player!.state.buffering;
      await delay(20500);
      phases.last['position_delta_ms'] = position.inMilliseconds - initial;
      phases.last['advance_events'] = advances - count;
      phases.last['width'] = player!.state.width;
      phases.last['height'] = player!.state.height;
      if (advances == count || position.inMilliseconds - initial < 10000) {
        phases.last['result'] = 'no_progress';
      }
    }, sample: alias);
    final sustained = phases.last['result'] == 'ok';
    if (iteration == 0) await capture('playback');
    await phase('playback', 'seek', iteration, () async {
      final controls = widgets<PlayerProgressSlider>();
      final duration = player!.state.duration.inMilliseconds;
      if (controls.isEmpty || duration <= 0) {
        phases.last['result'] = 'no_seek';
        return;
      }
      final slider = controls.first;
      final pre = position.inMilliseconds;
      final target = pre + 30000;
      phases.last['pre_seek_position_ms'] = pre;
      if (target > duration - 10000) {
        phases.last['result'] = 'no_seek';
        return;
      }
      slider.onSeekStart?.call();
      final observation = SeekObservation(
        preMs: pre,
        targetMs: target,
        startUs: now(),
      );
      seek = observation;
      slider.onSeek(Duration(milliseconds: target));
      slider.onSeekEnd?.call();
      while (!observation.recovered &&
          now() - observation.startUs < SeekObservation.timeoutUs) {
        await delay(50);
      }
      phases.last.addAll({
        'target_ms': target,
        'seek_start_us': observation.startUs,
        'first_target_position_ms': observation.firstMs,
        'first_target_position_us': observation.firstUs,
        'next_target_position_ms': observation.nextMs,
        'next_target_position_us': observation.nextUs,
        'recovery_us': observation.recovered
            ? observation.nextUs! - observation.startUs
            : null,
      });
      if (!observation.recovered) phases.last['result'] = 'timeout';
      seek = null;
    }, sample: alias);
    return sustained && phases.last['result'] == 'ok';
  } finally {
    for (final s in subs) {
      await s.cancel();
    }
    await mount(const SizedBox());
  }
}

Future<void> run() async {
  app = AppState();
  await phase('history', 'setup', 0, () async {
    await app.bootstrap().timeout(const Duration(seconds: 40));
  });
  events.add({
    'history_total': app.historyCount(sourceKey: ''),
    'history_loaded_default': app.recentHistory().length,
    'favorites_total': app.favorites().length,
  });
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.dark),
      home: RepaintBoundary(
        key: surface,
        child: ListenableBuilder(
          listenable: app,
          builder: (context, _) => ImageHeaderScope(
            rules: app.effectiveConfig?.headers ?? const <HeaderRule>[],
            child: ValueListenableBuilder<Widget>(
              valueListenable: screen,
              builder: (context, page, _) => Scaffold(body: page),
            ),
          ),
        ),
      ),
    ),
  );
  await delay(500);
  final playbackOnly = Platform.environment['PROBE_PLAYBACK_ONLY'] == '1';
  if (!playbackOnly) {
    await library('history', () => HistoryPage(state: app));
    await library('favorites', () => FavoritesPage(state: app));
    await browse();
  }
  if (Platform.environment['PROBE_LIBRARY_ONLY'] != '1') {
    final candidates = app
        .recentHistory(limit: 1000, sourceKey: '')
        .where((h) => app.playbackContextFor(h.sourceKey) != null)
        .take(1)
        .toList();
    bool selected = false;
    for (int n = 0; n < candidates.length; n++) {
      final alias = 'sample-${(n + 1).toString().padLeft(2, '0')}';
      final success = await playback(
        candidates[n],
        alias,
        -1,
      ).timeout(const Duration(seconds: 90));
      events.add({'sample': alias, 'result': success ? 'ok' : 'blocked'});
      if (success) {
        selected = true;
        for (int i = 0; i < 3; i++) {
          await playback(
            candidates[n],
            alias,
            i,
          ).timeout(const Duration(seconds: 90));
        }
        break;
      }
    }
    events.add({'scene': 'playback', 'result': selected ? 'ok' : 'blocked'});
  }
  await mount(const SizedBox());
  await delay(2000);
  app.endSessionCleanly();
  app.dispose();
  await Future.wait([app.androidExecutionShutdown, app.pythonEnvironmentIdle])
      .timeout(const Duration(seconds: 10));
  events.add({'stage': 'disposing', 'result': 'complete'});
  save();
  await windowManager.close();
}

Future<void> main() async {
  bool assertions = false;
  assert(() {
    assertions = true;
    return true;
  }());
  if (!kProfileMode ||
      assertions ||
      Platform.environment['PROBE_OPT_IN'] != '1') {
    throw StateError('profile opt in required');
  }
  installImageUserAgent();
  WidgetsFlutterBinding.ensureInitialized();
  installImageCacheBudget();
  MediaKit.ensureInitialized();
  await windowManager.ensureInitialized();
  await windowManager.setSize(const Size(1280, 800));
  await windowManager.show();
  File('${output.path}/app.pid').writeAsStringSync('$pid');
  events.add({
    'profile': kProfileMode,
    'assertions': assertions,
    'pid': pid,
    'device_pixel_ratio':
        WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio,
    'physical_width': WidgetsBinding
        .instance
        .platformDispatcher
        .views
        .first
        .physicalSize
        .width,
    'physical_height': WidgetsBinding
        .instance
        .platformDispatcher
        .views
        .first
        .physicalSize
        .height,
  });
  SchedulerBinding.instance.addTimingsCallback((batch) {
    for (final f in batch) {
      frames.add({
        'frame': f.frameNumber,
        'vsync_us': f.timestampInMicroseconds(ui.FramePhase.vsyncStart),
        'build_us': f.buildDuration.inMicroseconds,
        'raster_us': f.rasterDuration.inMicroseconds,
        'total_us': f.totalSpan.inMicroseconds,
        'delivered_us': now(),
      });
    }
  });
  try {
    await run();
  } catch (e, st) {
    stderr.writeln(e);
    stderr.writeln(st);
    events.add({'result': 'failed'});
    save();
    await windowManager.close();
  }
}
