import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/home_hero_startup_cache.dart';
import 'package:webhtv_pc/ui/home_hero_startup_image.dart';
import 'package:webhtv_pc/ui/poster_image.dart';

const _url = 'https://fixture.invalid/cache-work.png';
const _bound = Duration(seconds: 30);
const _smallHash =
    '6d3e33d5af584a866822ff2232125b7cb706eb4deea2e015b33288e6ce22e166';
const _paddedHash =
    '4c41c40ec47e5f964de2bd4a8c1849da6a103c009005d3d78a76af412a859c97';
// Independently assembled PNG: 1280x720, one RGB(36,104,171) palette entry.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAABQAAAALQAQMAAAD1s08VAAAAA1BMVEUkaKt0Hkgp'
    'AAAAh0lEQVR42u3BMQEAAADCoPVPbQlPoAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB4GsTfAAGc'
    '95RKAAAAAElFTkSuQmCC';

class _ExportCounter {
  int codecCalls = 0;
  int primedProviderKeys = 0;
  int toByteDataCalls = 0;
  int nativeCalls = 0;
  int handles = 0;
  int disposals = 0;
  int inFlight = 0;
  bool failNext = false;
  Completer<void>? gate;
  Completer<void>? _idle;
  final started = Completer<void>();
  final nativeWallUs = <int>[];

  Future<void> get idle => inFlight == 0 ? Future.value() : _idle!.future;

  void begin() {
    toByteDataCalls++;
    if (inFlight++ == 0) _idle = Completer<void>();
    if (!started.isCompleted) started.complete();
  }

  void end() {
    if (--inFlight == 0) _idle!.complete();
  }

  Map<String, Object> get evidence => {
    'fixtureCodecCalls': codecCalls,
    'primedProviderKeys': primedProviderKeys,
    'actualToByteDataCalls': toByteDataCalls,
    'actualNativeExports': nativeCalls,
    'nativeExportWallUs': nativeWallUs,
    'openImageHandles': handles - disposals,
  };
}

// Observes the boundary; pixel ownership and PNG encoding stay native.
class _CountedImage extends Fake implements ui.Image {
  _CountedImage(this.image, this.counter) {
    counter.handles++;
  }

  final ui.Image image;
  final _ExportCounter counter;

  @override
  int get width => image.width;
  @override
  int get height => image.height;
  @override
  bool get debugDisposed => image.debugDisposed;
  @override
  List<StackTrace>? debugGetOpenHandleStackTraces() =>
      image.debugGetOpenHandleStackTraces();
  @override
  ui.Image clone() => _CountedImage(image.clone(), counter);
  @override
  bool isCloneOf(ui.Image other) =>
      image.isCloneOf(other is _CountedImage ? other.image : other);

  @override
  Future<ByteData?> toByteData({
    ui.ImageByteFormat format = ui.ImageByteFormat.rawRgba,
  }) async {
    counter.begin();
    try {
      final gate = counter.gate;
      if (gate != null) await gate.future;
      if (counter.failNext) {
        counter.failNext = false;
        throw StateError('controlled export failure');
      }
      counter.nativeCalls++;
      final clock = Stopwatch()..start();
      try {
        return await image.toByteData(format: format);
      } finally {
        counter.nativeWallUs.add(clock.elapsedMicroseconds);
      }
    } finally {
      counter.end();
    }
  }

  @override
  void dispose() {
    counter.disposals++;
    image.dispose();
  }
}

class _TrackedCompleter extends ImageStreamCompleter {
  _TrackedCompleter(ImageInfo frame) {
    setImage(frame);
  }

  final listeners = <ImageStreamListener>{};

  @override
  void addListener(ImageStreamListener listener) {
    listeners.add(listener);
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    listeners.remove(listener);
    super.removeListener(listener);
  }
}

class _CallerFiles {
  int operations = 0;
  int writes = 0;
  int imageBytes = 0;
  int indexBytes = 0;
  final wallUs = <String, int>{};

  T record<T>(String operation, T Function() body) {
    operations++;
    final clock = Stopwatch()..start();
    try {
      return body();
    } finally {
      wallUs.update(
        operation,
        (value) => value + clock.elapsedMicroseconds,
        ifAbsent: () => clock.elapsedMicroseconds,
      );
    }
  }

  Map<String, Object> get evidence => {
    'callerSyncFileOperations': operations,
    'callerSyncWrites': writes,
    'callerImageWriteBytes': imageBytes,
    'callerIndexWriteBytes': indexBytes,
    'callerFileStageWallUs': wallUs,
  };
}

class _ObservedFile implements File {
  _ObservedFile(this.file, this.counter);

  final File file;
  final _CallerFiles counter;

  @override
  String get path => file.path;

  @override
  void createSync({bool recursive = false, bool exclusive = false}) =>
      counter.record('create', () {
        file.createSync(recursive: recursive, exclusive: exclusive);
      });

  @override
  void writeAsBytesSync(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) {
    counter.writes++;
    if (path.contains('index.json')) {
      counter.indexBytes += bytes.length;
    } else {
      counter.imageBytes += bytes.length;
    }
    counter.record('writeFlush', () {
      file.writeAsBytesSync(bytes, mode: mode, flush: flush);
    });
  }

  @override
  File renameSync(String newPath) =>
      counter.record('rename', () => file.renameSync(newPath));

  @override
  void deleteSync({bool recursive = false}) =>
      counter.record('delete', () => file.deleteSync(recursive: recursive));

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      counter.record('open', () => file.openSync(mode: mode));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CallerLoop {
  final clock = Stopwatch()..start();
  final ready = Completer<void>();
  late final Timer timer;
  int previousUs = 0;
  int ticks = 0;
  int maxGapUs = 0;
  int overFrameBudget = 0;

  _CallerLoop() {
    timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
      sample();
      ticks++;
      if (!ready.isCompleted) ready.complete();
    });
  }

  void reset() {
    previousUs = clock.elapsedMicroseconds;
    ticks = maxGapUs = overFrameBudget = 0;
  }

  void sample() {
    final now = clock.elapsedMicroseconds;
    final gap = now - previousUs;
    if (gap > maxGapUs) maxGapUs = gap;
    if (gap > 16667) overFrameBudget++;
    previousUs = now;
  }

  void stop() {
    sample();
    timer.cancel();
    clock.stop();
  }
}

Future<Map<String, Object>> _measure(
  String workload,
  Future<void> Function() action,
) async {
  final loop = _CallerLoop();
  final clock = Stopwatch();
  var callerReturnUs = 0;
  try {
    await loop.ready.future.timeout(_bound);
    loop.reset();
    clock.start();
    final work = action();
    callerReturnUs = clock.elapsedMicroseconds;
    await work.timeout(_bound);
  } finally {
    clock.stop();
    loop.stop();
  }
  return {
    'workload': workload,
    'mode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
    'os': Platform.operatingSystem,
    'wallUs': clock.elapsedMicroseconds,
    'callerReturnUs': callerReturnUs,
    'loopPeriodUs': 1000,
    'loopTicks': loop.ticks,
    'loopMaxGapUs': loop.maxGapUs,
    'loopGapsOver16667Us': loop.overFrameBudget,
  };
}

Future<void> _observeSave(
  _CallerFiles counter,
  Future<void> Function() action,
) {
  final parent = Zone.current;
  return IOOverrides.runZoned(
    action,
    createFile: (path) =>
        _ObservedFile(parent.run(() => File(path)), counter),
  );
}

Future<T> _offline<T>(Future<T> Function() body) => HttpOverrides.runZoned(
  body,
  createHttpClient: (_) =>
      throw StateError('unprimed fixture attempted network'),
);

String _digestRepeated(Uint8List bytes, int count) {
  var digest = '';
  for (var i = 0; i < count; i++) {
    digest = sha256.convert(bytes).toString();
  }
  return digest;
}

Future<(String, int)> _workerHash(Uint8List bytes, int count) =>
    Isolate.run(() {
      final clock = Stopwatch()..start();
      final digest = _digestRepeated(bytes, count);
      return (digest, clock.elapsedMicroseconds);
    });

HomeHeroStartupCandidate _candidate(String key, Uint8List bytes) =>
    HomeHeroStartupCandidate(
      key: key,
      sourceUrl: 'https://fixture.invalid/$key.png',
      title: 'Title $key',
      bytes: bytes,
    );

List<HomeHeroStartupCandidate> _workCandidates(Uint8List bytes, int count) => [
  for (var i = 0; i < count; i++)
    HomeHeroStartupCandidate(
      key: 'entry-$i'.padRight(256, 'k'),
      sourceUrl: 'https://fixture.invalid/$i.png?f='.padRight(4096, 'q'),
      title: 't' * 256,
      subtitle: 's' * 128,
      overview: 'o' * 2000,
      tags: ['a' * 64, 'b' * 64, 'c' * 64],
      bytes: bytes,
    ),
];

void _emit(String kind, Map<String, Object> evidence) {
  final payload = {
    'mode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
    'os': Platform.operatingSystem,
    ...evidence,
  };
  debugPrint('HOME_CACHE_$kind ${jsonEncode(payload)}');
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final imageCache = PaintingBinding.instance.imageCache;
  final handles = <ImageStreamCompleterHandle>[];
  final streams = <_TrackedCompleter>[];
  final counters = <_ExportCounter>[];
  final encoders = <HomeHeroStartupImageEncoder>[];
  final small = base64Decode(_png);
  final padded = Uint8List(6 * 1024 * 1024)
    ..setRange(0, small.length, small);
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('hero-cache-work-');
  });

  tearDown(() async {
    try {
      for (final encoder in encoders) {
        encoder.dispose();
      }
      for (final counter in counters) {
        final gate = counter.gate;
        if (gate != null && !gate.isCompleted) gate.complete();
        await counter.idle.timeout(_bound);
      }
      await Future<void>.value();
      imageCache.clear();
      imageCache.clearLiveImages();
      for (final handle in handles) {
        handle.dispose();
      }
      // Cache-owned handles are released by SDK post-frame callbacks.
      // These plain tests need runTest's frame scope, not a microtask delay.
      try {
        await binding.runTest(() async {
          binding.scheduleFrame();
          await binding.pump();
        }, () {}, description: 'cache fixture post-frame releases')
            .timeout(_bound);
      } finally {
        if (binding.inTest) binding.postTest();
      }
      _emit('FIXTURE', {
        'streams': streams.length,
        'listeners': streams.fold<int>(
          0, (total, stream) => total + stream.listeners.length,
        ),
        'imageHandles': counters.fold<int>(
          0, (total, counter) => total + counter.handles,
        ),
        'imageDisposals': counters.fold<int>(
          0, (total, counter) => total + counter.disposals,
        ),
      });
      for (final stream in streams) {
        expect(
          stream.listeners,
          isEmpty,
          reason: 'all export listeners detached',
        );
      }
      for (final counter in counters) {
        expect(
          counter.disposals,
          counter.handles,
          reason: 'native handles closed',
        );
      }
    } finally {
      handles.clear();
      streams.clear();
      counters.clear();
      encoders.clear();
      await root.delete(recursive: true);
    }
  });

  HomeHeroStartupImageEncoder encoder() {
    final result = HomeHeroStartupImageEncoder();
    encoders.add(result);
    return result;
  }

  Future<_ExportCounter> prime({
    Map<String, String>? headers,
    List<Map<String, String>> additionalHeaders = const [],
    _ExportCounter? observations,
  }) async {
    final counter = observations ?? _ExportCounter();
    if (observations == null) counters.add(counter);
    counter.codecCalls++;
    final codec = await ui.instantiateImageCodec(small);
    late ui.Image pixels;
    try {
      pixels = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    final stream = _TrackedCompleter(
      ImageInfo(image: _CountedImage(pixels, counter)),
    );
    streams.add(stream);
    handles.add(stream.keepAlive());
    // Each concrete SDK key needs priming, even for HTTP-equivalent headers.
    for (final variant in [headers, ...additionalHeaders]) {
      final key = await posterImageProvider(
        _url,
        headers: variant,
      ).obtainKey(ImageConfiguration.empty);
      imageCache.evict(key);
      imageCache.putIfAbsent(key, () => stream);
      counter.primedProviderKeys++;
    }
    return counter;
  }

  test('deterministic fixtures have independently fixed source hashes', () {
    expect(small.length, 207);
    expect(sha256.convert(small).toString(), _smallHash);
    expect(padded.length, 6291456);
    expect(sha256.convert(padded).toString(), _paddedHash);
  });

  test(
    'overlapping canonical requests perform one actual PNG export',
    () => _offline(() async {
      const firstHeaders = {
        'Referer': 'https://fixture.invalid/',
        'X-Mode': 'hd',
      };
      const equivalentHeaders = {
        'x-mode': 'hd',
        'referer': 'https://fixture.invalid/',
      };
      final counter = await prime(
        headers: firstHeaders,
        additionalHeaders: [equivalentHeaders],
      );
      counter.gate = Completer<void>();
      final exporter = encoder();
      late List<Uint8List?> result;
      final sample = await _measure('real-encoder-canonical-overlap', () async {
        final first = exporter.encode(_url, headers: firstHeaders);
        final second = exporter.encode(_url, headers: equivalentHeaders);
        await counter.started.future.timeout(_bound);
        await Future<void>.value();
        counter.gate!.complete();
        result = await Future.wait([first, second]).timeout(_bound);
      });
      _emit('EXPORT', {
        ...sample,
        'scenario': 'canonical-overlap',
        'fixtureBytes': small.length,
        'decodedWidth': 1280,
        'decodedHeight': 720,
        ...counter.evidence,
      });
      expect(result[0], isNotNull);
      expect(result[1], result[0]);
      expect(result[0]!.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      try {
        result[0]![0] = 0;
      } on UnsupportedError {
        // A read-only shared result also preserves waiter immutability.
      }
      expect(result[1]![0], 137, reason: 'one waiter cannot mutate another');
      expect(counter.toByteDataCalls, 1, reason: 'count exports, not requests');
      expect(counter.nativeCalls, 1);
    }),
  );

  test('successful export reuse cannot retain a mutated waiter result', () =>
      _offline(() async {
        final counter = await prime();
        final exporter = encoder();
        final first = await exporter.encode(_url).timeout(_bound);
        expect(first, isNotNull);
        try {
          first![0] = 0;
        } on UnsupportedError {
          // Sharing read-only encoded bytes is also safe.
        }
        final again = await exporter.encode(_url).timeout(_bound);
        expect(again, isNotNull);
        expect(again![0], 137);
        _emit('EXPORT', {'scenario': 'successful-reuse', ...counter.evidence});
        expect(counter.toByteDataCalls, 1);
      }));

  test(
    'changed header values do not share overlapping exports',
    () => _offline(() async {
      final counter = await prime(headers: const {'X-Mode': 'a'});
      await prime(headers: const {'X-Mode': 'b'}, observations: counter);
      counter.gate = Completer<void>();
      final exporter = encoder();
      final first = exporter.encode(_url, headers: const {'X-Mode': 'a'});
      final second = exporter.encode(_url, headers: const {'X-Mode': 'b'});
      await counter.started.future.timeout(_bound);
      await Future<void>.value();
      counter.gate!.complete();
      final result = await Future.wait([first, second]).timeout(_bound);
      expect(result.every((bytes) => bytes != null), isTrue);
      expect(counter.toByteDataCalls, 2);
      _emit('EXPORT', {'scenario': 'changed-headers', ...counter.evidence});
    }),
  );

  test(
    'one timed-out waiter does not cancel the other shared export',
    () => _offline(() async {
      final counter = await prime();
      counter.gate = Completer<void>();
      final exporter = encoder();
      final short = exporter.encode(_url, timeout: Duration.zero);
      final other = exporter.encode(_url);
      expect(await short.timeout(_bound), isNull);
      counter.gate!.complete();
      expect(await other.timeout(_bound), isNotNull);
      _emit('EXPORT', {'scenario': 'independent-timeout', ...counter.evidence});
      expect(counter.toByteDataCalls, 1);
      expect(counter.nativeCalls, 1);
    }),
  );

  test(
    'failed and wholly timed-out exports are retriable after late work',
    () => _offline(() async {
      final counter = await prime();
      final exporter = encoder();
      counter.failNext = true;
      expect(await exporter.encode(_url).timeout(_bound), isNull);
      expect(await exporter.encode(_url).timeout(_bound), isNotNull);
      expect(counter.toByteDataCalls, 2);
      exporter.clear();
      counter.gate = Completer<void>();
      expect(
        await exporter.encode(_url, timeout: Duration.zero).timeout(_bound),
        isNull,
      );
      counter.gate!.complete();
      await counter.idle.timeout(_bound);
      expect(await exporter.encode(_url).timeout(_bound), isNotNull);
      expect(
        counter.toByteDataCalls,
        4,
        reason: 'late timeout cannot be retained',
      );
      _emit('EXPORT', {
        'scenario': 'failure-timeout-retry',
        ...counter.evidence,
      });
    }),
  );

  test(
    'clear drops old generation; dispose rejects new and late work',
    () => _offline(() async {
      final counter = await prime();
      counter.gate = Completer<void>();
      final exporter = encoder();
      final old = exporter.encode(_url);
      await counter.started.future.timeout(_bound);
      exporter.clear();
      expect(await old.timeout(_bound), isNull);
      counter.gate!.complete();
      await counter.idle.timeout(_bound);
      expect(await exporter.encode(_url).timeout(_bound), isNotNull);
      expect(
        counter.toByteDataCalls,
        2,
        reason: 'clear must invalidate retention',
      );
      exporter.clear();
      counter.gate = Completer<void>();
      final pending = exporter.encode(_url);
      await Future<void>.value();
      exporter.dispose();
      expect(await pending.timeout(_bound), isNull);
      final before = counter.toByteDataCalls;
      expect(await exporter.encode(_url), isNull);
      expect(counter.toByteDataCalls, before);
      counter.gate!.complete();
      await counter.idle.timeout(_bound);
      _emit('EXPORT', {'scenario': 'clear-dispose', ...counter.evidence});
    }),
  );

  test(
    'new decoded image identity refreshes the same URL',
    () => _offline(() async {
      final exporter = encoder();
      final first = await prime();
      expect(await exporter.encode(_url).timeout(_bound), isNotNull);
      final replacement = await prime();
      expect(await exporter.encode(_url).timeout(_bound), isNotNull);
      expect(first.toByteDataCalls, 1);
      expect(replacement.toByteDataCalls, 1);
      _emit('EXPORT', {
        'scenario': 'replacement-image',
        ...replacement.evidence,
      });
    }),
  );

  test('bounded byte/hash/index/native/commit caller work probe', () async {
    final observedSaves = <_CallerFiles>[];
    for (final fixture in [
      ('small', small, _smallHash),
      ('padded', padded, _paddedHash),
    ]) {
      final (label, bytes, expectedHash) = fixture;
      Uint8List? copied;
      final copy = await _measure('byte-copy-$label-12', () async {
        for (var i = 0; i < 12; i++) {
          copied = Uint8List.fromList(bytes);
        }
      });
      expect(sha256.convert(copied!).toString(), expectedHash);
      _emit('WORK', {...copy, 'sourceBytes': bytes.length, 'copies': 12});

      var digest = '';
      final callerHash = await _measure(
        'sha256-caller-control-$label-12',
        () async { digest = _digestRepeated(bytes, 12); },
      );
      expect(digest, expectedHash);
      _emit('WORK', {...callerHash, 'sourceBytes': bytes.length, 'hashes': 12});
      var workerWorkUs = 0;
      final workerHash = await _measure(
        'sha256-worker-control-$label-12',
        () async {
          final result = await _workerHash(bytes, 12);
          digest = result.$1;
          workerWorkUs = result.$2;
        },
      );
      expect(digest, expectedHash);
      _emit('WORK', {
        ...workerHash,
        'workerWorkUs': workerWorkUs,
        'sourceBytes': bytes.length,
        'hashes': 12,
      });

      final records = [
        for (final candidate in _workCandidates(bytes, 12))
          {
            'key': candidate.key,
            'sourceUrl': candidate.sourceUrl,
            'title': candidate.title,
            'subtitle': candidate.subtitle,
            'overview': candidate.overview,
            'tags': candidate.tags,
            'file': '${'0' * 64}.png',
            'sha256': expectedHash,
            'size': bytes.length,
            'width': 1280,
            'height': 720,
          },
      ];
      List<int> indexBytes = [];
      final index = await _measure('json-index-control-$label-12', () async {
        indexBytes = utf8.encode(jsonEncode({
          'version': 1,
          'scope': '0' * 64,
          'entries': records,
        }));
      });
      expect(indexBytes.length, lessThanOrEqualTo(256 * 1024));
      _emit('WORK', {...index, 'entries': 12, 'indexBytes': indexBytes.length});

      var codecCalls = 0;
      final native = await _measure(
        'native-decode-control-$label-12', () async {
        for (var i = 0; i < 12; i++) {
          codecCalls++;
          final codec = await ui.instantiateImageCodec(bytes);
          try {
            final image = (await codec.getNextFrame()).image;
            try {
              expect([image.width, image.height], [1280, 720]);
            } finally {
              image.dispose();
            }
          } finally {
            codec.dispose();
          }
        }
      });
      _emit('WORK', {
        ...native,
        'codecCalls': codecCalls,
        'sourceBytes': bytes.length,
      });

      for (final count in [3, 12]) {
        final directory = Directory('${root.path}/$label-$count');
        final cache = count == 3
            ? HomeHeroStartupCache(directory: directory)
            : HomeHeroStartupCache.session(directory: directory);
        final candidates = _workCandidates(bytes, count);
        final files = _CallerFiles();
        final save = await _measure(
          'real-cache-save-$label-$count',
          () => _observeSave(
            files,
            () => cache.save('cache-work', candidates),
          ),
        );
        observedSaves.add(files);
        final restored = await cache.readAsync('cache-work').timeout(_bound);
        expect(restored, hasLength(count));
        expect(restored.first.key, 'entry-0'.padRight(256, 'k'));
        expect([restored.first.width, restored.first.height], [1280, 720]);
        for (final item in restored) {
          final stored = File(item.filePath).readAsBytesSync();
          expect(stored.length, bytes.length);
          expect(sha256.convert(stored).toString(), expectedHash);
        }
        final namespace = count == 3
            ? 'home-hero-startup-v1'
            : 'home-hero-session-v1';
        final storedIndex = File('${directory.path}/$namespace/index.json');
        final raw = jsonDecode(storedIndex.readAsStringSync()) as Map;
        expect(raw.keys.toSet(), {'version', 'scope', 'entries'});
        expect(raw['version'], 1);
        final entry = (raw['entries'] as List).first as Map;
        expect(entry['sha256'], expectedHash);
        expect(entry['size'], bytes.length);
        expect(sha256.convert(bytes).toString(), expectedHash);
        _emit('WORK', {
          ...save,
          ...files.evidence,
          'entries': count,
          'sourceBytes': bytes.length,
          'totalImageBytes': bytes.length * count,
          'publishedIndexBytes': storedIndex.lengthSync(),
          'sourceSha256': expectedHash,
          'readbackEntries': restored.length,
        });
      }
    }
    // Deterministic RED: a loop-gap threshold alone would be machine-dependent.
    for (final files in observedSaves) {
      expect(
        files.writes,
        0,
        reason: 'real cache commit must not synchronously write on caller',
      );
      expect(
        files.operations,
        0,
        reason: 'real file transaction must leave caller',
      );
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('cached metadata matching accepts clipped values and rejects retained old metadata', () async {
    final cache = HomeHeroStartupCache.session(directory: root);
    final candidate = HomeHeroStartupCandidate(
      key: 'metadata', sourceUrl: 'https://fixture.invalid/art.png#same',
      title: 'a' * 255 + '\u{1f680}',
      bytes: small, subtitle: 's' * 140, overview: 'o' * 2050,
      tags: ['x' * 80, 'second', 'third', 'not-stored'],
    );
    await cache.save('metadata', [candidate]);
    final stored = (await cache.readAsync('metadata')).single;
    expect(stored.matchesMetadata(candidate), isTrue);
    expect(stored.title, 'a' * 255);
    expect(stored.matchesMetadata(HomeHeroStartupCandidate(
      key: candidate.key, sourceUrl: candidate.sourceUrl, title: 'new title',
      bytes: small, subtitle: candidate.subtitle, overview: candidate.overview,
      tags: candidate.tags,
    )), isFalse);
  });

  test('worker index publication failure preserves a valid prior index', () async {
    final cache = HomeHeroStartupCache(directory: root);
    await cache.save('publish-fault', [_candidate('old', small)]);
    final old = (await cache.readAsync('publish-fault')).single;
    final namespace = File(old.filePath).parent;
    final index = File('${namespace.path}/index.json');
    final priorIndex = await index.readAsBytes();
    final priorImage = await File(old.filePath).readAsBytes();
    // First one-image commit reserves serial1..4; the next image/index use5/6.
    final obstacle = Directory('${namespace.path}/index.json.6.tmp');
    await obstacle.create();
    await cache.save('publish-fault', [_candidate('new', small)]);
    expect(await index.readAsBytes(), priorIndex);
    expect(await File(old.filePath).readAsBytes(), priorImage);
    expect((await cache.readAsync('publish-fault')).single.key, 'old');
    expect(await obstacle.exists(), isTrue);
    final images = namespace.listSync().whereType<File>()
        .where((file) => file.path.endsWith('.png')).toList();
    expect(images.map((file) => file.path), [old.filePath],
        reason: 'failed worker index publication must prune prepared orphans');
    await obstacle.delete();
    await cache.save('publish-fault', [_candidate('new', small)]);
    expect((await cache.readAsync('publish-fault')).single.key, 'new');
  });

  test(
    'shared-root load/clear/save ordering rejects stale generations',
    () async {
      final first = HomeHeroStartupCache.session(directory: root);
      final second = HomeHeroStartupCache.session(directory: root);
      await first.save('old-scope', [_candidate('old', small)]);
      final started = Completer<void>();
      Iterable<HomeHeroStartupCandidate> pending() sync* {
        started.complete();
        yield _candidate('pending', padded);
      }

      final saving = first.save('old-scope', pending());
      await started.future.timeout(_bound);
      final stale = second.readAsync('old-scope');
      final clearing = second.clear();
      final latest = first.save('new-scope', [_candidate('new', small)]);
      await Future.wait([saving, clearing, latest]).timeout(_bound);
      expect(await stale.timeout(_bound), isEmpty);
      expect(await second.readAsync('old-scope').timeout(_bound), isEmpty);
      final restored = await second.readAsync('new-scope').timeout(_bound);
      expect(restored.single.key, 'new');
      expect(File(restored.single.filePath).readAsBytesSync(), small);
      expect(sha256.convert(padded).toString(), _paddedHash);
      _emit('ORDER', {
        'staleReadEntries': 0,
        'finalKeys': ['new'],
        'sharedRoot': true,
      });
    },
  );
}
