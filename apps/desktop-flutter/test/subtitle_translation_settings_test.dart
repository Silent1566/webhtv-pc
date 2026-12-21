import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/subtitle_translation.dart';
import 'package:webhtv_pc/services/subtitle_translation_settings_store.dart';

void main() {
  test(
    'settings never save a file the loader would truncate or reject',
    () async {
      final root = Directory.systemTemp.createTempSync(
        'webhtv-subtranslate-limit-test',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final store = SubtitleTranslationSettingsStore(
        path: '${root.path}/subtitle-translation.json',
      );
      await store.load();
      expect(
        await store.save(SubtitleTranslationSettings(targetLanguage: 'en')),
        isTrue,
      );
      final before = File(store.path).readAsStringSync();
      final tooMany = SubtitleTranslationSettings(
        services: List.generate(
          65,
          (i) => SubtitleTranslationServiceConfig(
            id: 'service-$i',
            name: 'fixture',
            protocol: SubtitleTranslationProtocol.custom,
            endpoint: 'https://fixture.invalid',
          ),
        ),
      );
      expect(await store.save(tooMany), isFalse);
      expect(File(store.path).readAsStringSync(), before);
    },
  );

  test(
    'settings persist independently of global AI and subtitle sources',
    () async {
      final root = Directory.systemTemp.createTempSync(
        'webhtv-subtranslate-settings-test',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final global = File('${root.path}/settings.json')
        ..writeAsStringSync(
          '{"ai":{"apiKey":"original"},"subtitle":{"httpToken":"keep"}}',
        );
      final path = '${root.path}/subtitle-translation.json';
      final store = SubtitleTranslationSettingsStore(path: path);
      await store.load();
      expect(store.settings.selectedServiceId, '');
      final next = SubtitleTranslationSettings(
        selectedServiceId: 'custom',
        targetLanguage: 'ja',
        services: const [
          SubtitleTranslationServiceConfig(
            id: 'custom',
            name: '私人服务',
            protocol: SubtitleTranslationProtocol.custom,
            endpoint: 'https://fixture.invalid',
            apiKey: 'private-key',
          ),
        ],
      );
      expect(await store.save(next), isTrue);
      final reloaded = SubtitleTranslationSettingsStore(path: path);
      await reloaded.load();
      expect(reloaded.settings.targetLanguage, 'ja');
      expect(reloaded.settings.services.single.apiKey, 'private-key');
      expect(jsonDecode(global.readAsStringSync()), {
        'ai': {'apiKey': 'original'},
        'subtitle': {'httpToken': 'keep'},
      });
      expect(reloaded.settings.toString(), isNot(contains('private-key')));
    },
  );

  test('corrupt settings cannot be overwritten by a silent default', () async {
    final root = Directory.systemTemp.createTempSync(
      'webhtv-subtranslate-corrupt-test',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final file = File('${root.path}/subtitle-translation.json')
      ..writeAsStringSync('{broken');
    final store = SubtitleTranslationSettingsStore(path: file.path);
    await store.load();
    expect(store.error, isNotNull);
    expect(
      await store.save(SubtitleTranslationSettings(targetLanguage: 'en')),
      isFalse,
    );
    expect(file.readAsStringSync(), '{broken');
  });

  test('queued saves keep the latest independent service selection', () async {
    final root = Directory.systemTemp.createTempSync(
      'webhtv-subtranslate-queue-test',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final store = SubtitleTranslationSettingsStore(
      path: '${root.path}/subtitle-translation.json',
    );
    await store.load();
    final results = await Future.wait([
      store.save(SubtitleTranslationSettings(selectedServiceId: 'google-gtx')),
      store.save(
        SubtitleTranslationSettings(
          selectedServiceId: 'mymemory',
          targetLanguage: 'en',
        ),
      ),
    ]);
    expect(results, [true, true]);
    final reloaded = SubtitleTranslationSettingsStore(path: store.path);
    await reloaded.load();
    expect(reloaded.settings.selectedServiceId, 'mymemory');
    expect(reloaded.settings.targetLanguage, 'en');
  });
}
