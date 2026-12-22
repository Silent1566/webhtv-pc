import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/ai_config.dart';
import 'package:webhtv_pc/core/audio_ai/srt_cues.dart';
import 'package:webhtv_pc/core/subtitle_translation.dart';
import 'package:webhtv_pc/services/subtitle_translation_service.dart';

const custom = SubtitleTranslationServiceConfig(
  id: 'custom',
  name: '本地翻译',
  protocol: SubtitleTranslationProtocol.custom,
  endpoint: 'http://127.0.0.1:9',
  apiKey: 'api-key-secret',
);

SrtDocument document([int count = 2]) => SrtDocument(
  source: 'original fixture',
  cues: List.generate(
    count,
    (i) => SrtCue(
      index: i + 1,
      startMs: i * 2000,
      endMs: i * 2000 + 1000,
      text: 'private subtitle ${i + 1}',
    ),
  ),
);

void main() {
  test(
    'stop during a rate-limit delay cancels pending backoff timers',
    () async {
      final token = SubtitleTranslationCancellation();
      final arrived = Completer<void>();
      var calls = 0;
      final service = SubtitleTranslationService(
        client: MockClient((_) async {
          calls++;
          arrived.complete();
          return http.Response('', 429, headers: {'retry-after': '30'});
        }),
        minRequestInterval: Duration.zero,
      );
      addTearDown(service.dispose);
      final pending = service.translateDocument(
        document: document(1),
        service: custom,
        targetLanguage: 'en',
        cancellation: token,
      );
      final cancelled = expectLater(
        pending,
        throwsA(
          isA<SubtitleTranslationException>().having(
            (e) => e.code,
            'code',
            SubtitleTranslationFailure.cancelled,
          ),
        ),
      );
      await arrived.future;
      await Future<void>.delayed(Duration.zero);
      token.cancel();
      await cancelled;
      expect(calls, 1);
    },
  );

  test(
    'DeepL keeps simplified and traditional Chinese targets distinct',
    () async {
      final targets = <String>[];
      final service = SubtitleTranslationService(
        client: MockClient((request) async {
          expect(request.url.toString(), 'https://api.deepl.com/v2/translate');
          expect(request.headers['Authorization'], 'DeepL-Auth-Key fixture');
          targets.add(
            (jsonDecode(request.body) as Map)['target_lang'] as String,
          );
          return http.Response(
            jsonEncode({
              'translations': [
                {'text': 'translated'},
              ],
            }),
            200,
          );
        }),
        minRequestInterval: Duration.zero,
      );
      addTearDown(service.dispose);
      const config = SubtitleTranslationServiceConfig(
        id: 'deepl',
        name: 'DeepL',
        protocol: SubtitleTranslationProtocol.deepL,
        apiKey: 'fixture',
      );
      for (final target in ['zh-CN', 'zh-TW']) {
        expect(
          await service.translateDocument(
            document: document(1),
            service: config,
            targetLanguage: target,
          ),
          {1: 'translated'},
        );
      }
      expect(targets, ['ZH-HANS', 'ZH-HANT']);
    },
  );
  test('response size is capped before decoding any subtitle body', () async {
    final service = SubtitleTranslationService(
      client: MockClient(
        (_) async => http.Response('x' * (512 * 1024 + 1), 200),
      ),
      minRequestInterval: Duration.zero,
    );
    addTearDown(service.dispose);
    await expectLater(
      service.translateDocument(
        document: document(1),
        service: custom,
        targetLanguage: 'en',
      ),
      throwsA(
        isA<SubtitleTranslationException>().having(
          (e) => e.code,
          'code',
          SubtitleTranslationFailure.tooLarge,
        ),
      ),
    );
  });

  test(
    'translation failures never expose subtitle text or credentials',
    () async {
      final service = SubtitleTranslationService(
        translateBatch:
            ({
              required service,
              required cues,
              required targetLanguage,
              required cancellation,
            }) async {
              throw StateError('private subtitle api-key-secret');
            },
        minRequestInterval: Duration.zero,
        retryDelay: Duration.zero,
      );
      addTearDown(service.dispose);
      await expectLater(
        service.translateDocument(
          document: document(1),
          service: custom,
          targetLanguage: 'en',
        ),
        throwsA(
          isA<SubtitleTranslationException>()
              .having(
                (e) => e.message,
                'safe message',
                isNot(contains('private subtitle')),
              )
              .having(
                (e) => e.toString(),
                'safe details',
                isNot(contains('api-key-secret')),
              ),
        ),
      );
    },
  );

  test('whole-track output preserves original cue IDs and timing', () async {
    final service = SubtitleTranslationService(
      translateBatch: ({
        required service,
        required cues,
        required targetLanguage,
        required cancellation,
      }) async => {for (final cue in cues) cue.index: '译文 ${cue.index}'},
      minRequestInterval: Duration.zero,
    );
    addTearDown(service.dispose);
    final source = document();
    final translated = await service.translateDocument(
      document: source,
      service: custom,
      targetLanguage: 'zh-CN',
    );
    expect(translated, {1: '译文 1', 2: '译文 2'});
    final rendered = SrtDocument.parse(source.withTranslations(translated));
    expect(rendered.cues.map((c) => [c.index, c.startMs, c.endMs]).toList(), [
      [1, 0, 1000],
      [2, 2000, 3000],
    ]);
    expect(source.cues.first.text, 'private subtitle 1');
  });

  test('custom requests use numbered segments and forbid redirects', () async {
    final client = MockClient((request) async {
      expect(request.url.toString(), 'http://127.0.0.1:9/v1/translate');
      expect(request.followRedirects, isFalse);
      expect(request.headers['Authorization'], 'Bearer api-key-secret');
      expect(jsonDecode(request.body), {
        'target_language': 'en',
        'segments': [
          {'id': '1', 'text': 'private subtitle 1'},
          {'id': '2', 'text': 'private subtitle 2'},
        ],
      });
      return http.Response(
        jsonEncode({
          'segments': [
            {'id': '2', 'text': 'two'},
            {'id': '1', 'text': 'one'},
          ],
        }),
        200,
      );
    });
    final service = SubtitleTranslationService(
      client: client,
      minRequestInterval: Duration.zero,
    );
    addTearDown(service.dispose);
    final result = await service.translateDocument(
      document: document(),
      service: custom,
      targetLanguage: 'en',
    );
    expect(result, {1: 'one', 2: 'two'});
  });

  test(
    'missing, duplicate or extra numbered IDs never yield partial tracks',
    () async {
      for (final segments in [
        [
          {'id': '1', 'text': 'one'},
        ],
        [
          {'id': '1', 'text': 'one'},
          {'id': '1', 'text': 'dup'},
        ],
        [
          {'id': '1', 'text': 'one'},
          {'id': '3', 'text': 'extra'},
        ],
        [
          {'id': '01', 'text': 'one'},
          {'id': '2', 'text': 'two'},
        ],
        [
          {'id': '1', 'text': ''},
          {'id': '2', 'text': 'two'},
        ],
      ]) {
        final service = SubtitleTranslationService(
          client: MockClient(
            (_) async => http.Response(jsonEncode({'segments': segments}), 200),
          ),
          minRequestInterval: Duration.zero,
          retryDelay: Duration.zero,
        );
        await expectLater(
          service.translateDocument(
            document: document(),
            service: custom,
            targetLanguage: 'en',
          ),
          throwsA(isA<SubtitleTranslationException>()),
        );
        service.dispose();
      }
    },
  );

  test(
    'late cancellation rejects response and does not populate cache',
    () async {
      final response = Completer<Map<int, String>>();
      var calls = 0;
      final service = SubtitleTranslationService(
        translateBatch:
            ({
              required service,
              required cues,
              required targetLanguage,
              required cancellation,
            }) {
              calls++;
              return calls == 1 ? response.future : Future.value({1: 'new'});
            },
        minRequestInterval: Duration.zero,
      );
      addTearDown(service.dispose);
      final token = SubtitleTranslationCancellation();
      final pending = service.translateDocument(
        document: document(1),
        service: custom,
        targetLanguage: 'en',
        cancellation: token,
      );
      final rejected = expectLater(
        pending,
        throwsA(
          isA<SubtitleTranslationException>().having(
            (e) => e.code,
            'code',
            SubtitleTranslationFailure.cancelled,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      token.cancel();
      response.complete({1: 'late'});
      await rejected;
      expect(
        await service.translateDocument(
          document: document(1),
          service: custom,
          targetLanguage: 'en',
        ),
        {1: 'new'},
      );
      expect(calls, 2);
    },
  );

  test('source cue IDs must be unique positive integers', () async {
    final service = SubtitleTranslationService(
      translateBatch: ({
        required service,
        required cues,
        required targetLanguage,
        required cancellation,
      }) async => {for (final cue in cues) cue.index: 'translated'},
      minRequestInterval: Duration.zero,
    );
    addTearDown(service.dispose);
    final invalid = SrtDocument(
      source: 'invalid fixture',
      cues: const [
        SrtCue(index: 1, startMs: 0, endMs: 1000, text: 'line'),
        SrtCue(index: 1, startMs: 2000, endMs: 3000, text: 'duplicate'),
      ],
    );
    await expectLater(
      service.translateDocument(
        document: invalid,
        service: custom,
        targetLanguage: 'en',
      ),
      throwsA(isA<SubtitleTranslationException>()),
    );
  });

  test('cache is isolated by recipient, language and credentials', () async {
    var calls = 0;
    final service = SubtitleTranslationService(
      translateBatch:
          ({
            required service,
            required cues,
            required targetLanguage,
            required cancellation,
          }) async {
            calls++;
            return {for (final cue in cues) cue.index: 'result $calls'};
          },
      minRequestInterval: Duration.zero,
    );
    addTearDown(service.dispose);
    expect(
      await service.translateDocument(
        document: document(1),
        service: custom,
        targetLanguage: 'en',
      ),
      {1: 'result 1'},
    );
    expect(
      await service.translateDocument(
        document: document(1),
        service: custom,
        targetLanguage: 'en',
      ),
      {1: 'result 1'},
    );
    expect(
      await service.translateDocument(
        document: document(1),
        service: custom,
        targetLanguage: 'ja',
      ),
      {1: 'result 2'},
    );
    expect(
      await service.translateDocument(
        document: document(1),
        service: custom.copyWith(apiKey: 'other'),
        targetLanguage: 'en',
      ),
      {1: 'result 3'},
    );
    expect(calls, 3);
  });

  test(
    'HTTP 429 retries only the selected service and respects the attempt cap',
    () async {
      final hosts = <String>[];
      final service = SubtitleTranslationService(
        client: MockClient((request) async {
          hosts.add(request.url.host);
          return http.Response(
            'private subtitle api-key-secret',
            429,
            headers: {'retry-after': '0'},
          );
        }),
        minRequestInterval: Duration.zero,
        retryDelay: Duration.zero,
      );
      addTearDown(service.dispose);
      await expectLater(
        service.translateDocument(
          document: document(1),
          service: custom,
          targetLanguage: 'en',
        ),
        throwsA(
          isA<SubtitleTranslationException>().having(
            (e) => e.code,
            'code',
            SubtitleTranslationFailure.rateLimited,
          ),
        ),
      );
      expect(hosts, ['127.0.0.1', '127.0.0.1', '127.0.0.1']);
    },
  );

  test('redirects never resend subtitles or credentials elsewhere', () async {
    var calls = 0;
    final service = SubtitleTranslationService(
      client: MockClient((request) async {
        calls++;
        return http.Response(
          '',
          302,
          headers: {'location': 'https://other.invalid'},
        );
      }),
      minRequestInterval: Duration.zero,
      retryDelay: Duration.zero,
    );
    addTearDown(service.dispose);
    await expectLater(
      service.translateDocument(
        document: document(1),
        service: custom,
        targetLanguage: 'en',
      ),
      throwsA(
        isA<SubtitleTranslationException>().having(
          (e) => e.code,
          'code',
          SubtitleTranslationFailure.redirect,
        ),
      ),
    );
    expect(calls, 1);
  });

  test('four AI protocols reuse established request specifications', () async {
    const output = '[{"id":"1","text":"translated"}]';
    final cases = {
      SubtitleTranslationProtocol.openAiResponses: (
        '/v1/responses',
        'input',
        {'output_text': output},
      ),
      SubtitleTranslationProtocol.openAiChat: (
        '/v1/chat/completions',
        'messages',
        {
          'choices': [
            {
              'message': {'content': output},
            },
          ],
        },
      ),
      SubtitleTranslationProtocol.anthropicMessages: (
        '/v1/messages',
        'messages',
        {
          'content': [
            {'type': 'text', 'text': output},
          ],
        },
      ),
      SubtitleTranslationProtocol.geminiNative: (
        '/v1beta/models/fixture:generateContent',
        'contents',
        {
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': output},
                ],
              },
            },
          ],
        },
      ),
    };
    for (final entry in cases.entries) {
      final config = custom.copyWith(
        protocol: entry.key,
        endpoint: 'https://fixture.invalid',
        model: 'fixture',
      );
      final service = SubtitleTranslationService(
        client: MockClient((request) async {
          expect(request.url.path, entry.value.$1);
          final body = jsonDecode(request.body) as Map;
          expect(body.containsKey(entry.value.$2), isTrue);
          expect(request.followRedirects, isFalse);
          return http.Response(jsonEncode(entry.value.$3), 200);
        }),
        minRequestInterval: Duration.zero,
      );
      expect(
        await service.translateDocument(
          document: document(1),
          service: config,
          targetLanguage: 'en',
        ),
        {1: 'translated'},
      );
      service.dispose();
    }
  });

  test(
    'public services are explicit recipients and never inherit API keys',
    () async {
      for (final protocol in [
        SubtitleTranslationProtocol.googleGtx,
        SubtitleTranslationProtocol.myMemory,
      ]) {
        final service = SubtitleTranslationService(
          client: MockClient((request) async {
            expect(request.headers.containsKey('Authorization'), isFalse);
            expect(request.url.queryParameters['q'], 'private subtitle 1');
            return protocol == SubtitleTranslationProtocol.googleGtx
                ? http.Response(
                    '[[["public result","original",null,null]],null,"en"]',
                    200,
                  )
                : http.Response(
                    '{"responseStatus":200,"responseData":{"translatedText":"public result"}}',
                    200,
                  );
          }),
          minRequestInterval: Duration.zero,
        );
        final config = SubtitleTranslationServiceConfig(
          id: 'public',
          name: 'Public',
          protocol: protocol,
        );
        expect(
          await service.translateDocument(
            document: document(1),
            service: config,
            targetLanguage: 'zh-CN',
          ),
          {1: 'public result'},
        );
        service.dispose();
      }
    },
  );

  test(
    'invalid endpoint and header credentials fail before any request',
    () async {
      var calls = 0;
      final service = SubtitleTranslationService(
        client: MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }),
      );
      addTearDown(service.dispose);
      for (final config in [
        custom.copyWith(endpoint: 'https://user:fixture@fixture.invalid'),
        custom.copyWith(apiKey: 'secret\r\nInjected: yes'),
        custom.copyWith(endpoint: 'http://public.invalid'),
      ]) {
        await expectLater(
          service.translateDocument(
            document: document(1),
            service: config,
            targetLanguage: 'en',
          ),
          throwsA(isA<SubtitleTranslationException>()),
        );
      }
      expect(calls, 0);
    },
  );

  test(
    'current AI service reads but never mutates the global configuration',
    () {
      const global = AiConfig(
        enabled: true,
        protocol: AiProtocol.openAiChat,
        endpoint: 'https://fixture.invalid/v1',
        apiKey: 'secret',
        model: 'fixture',
      );
      final selected = SubtitleTranslationServiceConfig.fromAi(global);
      expect(selected.protocol, SubtitleTranslationProtocol.openAiChat);
      expect(selected.apiKey, 'secret');
      expect(global.endpoint, 'https://fixture.invalid/v1');
      expect(selected.toString(), isNot(contains('secret')));
    },
  );
}
