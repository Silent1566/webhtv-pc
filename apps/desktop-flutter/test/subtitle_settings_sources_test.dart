import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/subtitle_settings.dart';
import 'package:webhtv_pc/services/subtitle_providers.dart';

void main() {
  group('三源设置（计划 Task 1）', () {
    test('默认免密钥源开启，需密钥源与本地/HTTP 关闭', () {
      final settings = SubtitleSettings();
      expect(settings.assrtToken, '');
      expect(settings.hasAssrt, isFalse);
      expect(settings.hasXunlei, isTrue);
      expect(settings.hasShooter, isTrue);
      expect(settings.hasAnyProvider, isTrue);
      expect(settings.isEnabled, isFalse);
      expect(settings.disabledSourceIds, [
        'local',
        'http',
        'assrt',
        'subdl',
        'opensubtitles',
        'subsource',
      ]);
    });

    test('序列化往返：新字段平铺在既有 subtitles 段内', () {
      final settings = SubtitleSettings(
        assrtToken: '  tok  ',
        xunleiEnabled: false,
        shooterEnabled: false,
      );
      final json = settings.toJson();
      expect(json['assrtToken'], 'tok');
      expect(json['xunleiEnabled'], false);
      expect(json['shooterEnabled'], false);

      final restored = SubtitleSettings.fromJson(jsonDecode(jsonEncode(json)));
      // 字段在写盘时被 trim（与 httpEndpoint/httpToken 同口径），所以逐字段比，
      // 不要拿构造时的原始对象比相等。
      expect(restored.assrtToken, 'tok');
      expect(restored.xunleiEnabled, isFalse);
      expect(restored.shooterEnabled, isFalse);
      expect(restored.hasAnyProvider, isTrue);
    });

    test('默认值不写进 JSON：恢复默认后键消失', () {
      final json = SubtitleSettings().toJson();
      expect(json.containsKey('assrtToken'), isFalse);
      expect(json.containsKey('xunleiEnabled'), isFalse);
      expect(json.containsKey('shooterEnabled'), isFalse);
    });

    test('旧版本 JSON 缺新字段时回落默认，不抛', () {
      final restored = SubtitleSettings.fromJson({
        'autoMatch': true,
        'httpEndpoint': 'https://a.test/s',
      });
      expect(restored.hasHttpProvider, isTrue);
      expect(restored.hasXunlei, isTrue);
      expect(restored.hasShooter, isTrue);
      expect(restored.hasSubtitleDb, isTrue);
      expect(restored.hasGestdown, isTrue);
      expect(restored.hasSubtis, isTrue);
      expect(restored.hasSubdl, isFalse);
      expect(restored.disabledSourceIds, isNot(contains('http')));
    });

    test('只开迅雷也算「有源」', () {
      expect(SubtitleSettings(xunleiEnabled: true).hasAnyProvider, isTrue);
      expect(SubtitleSettings(shooterEnabled: true).hasAnyProvider, isTrue);
      expect(SubtitleSettings(assrtToken: 't').hasAnyProvider, isTrue);
    });

    test('copyWith 只改指定字段', () {
      final base = SubtitleSettings(assrtToken: 't', xunleiEnabled: true);
      final next = base.copyWith(shooterEnabled: true);
      expect(next.assrtToken, 't');
      expect(next.xunleiEnabled, isTrue);
      expect(next.shooterEnabled, isTrue);
      expect(next.autoMatch, base.autoMatch);
      expect(next.preferredLanguages, base.preferredLanguages);
    });
  });

  group('字幕源错误脱敏', () {
    test('隐藏 token、api_key 和 X-API-Key 值', () {
      final message = sanitizeSubtitleReason(
        Exception(
          'token=assrt-secret api_key=subdl-secret X-API-Key: subsource-secret',
        ),
      );

      expect(message, contains('token=***'));
      expect(message, contains('api_key=***'));
      expect(message, contains('X-API-Key: ***'));
      expect(message, isNot(contains('assrt-secret')));
      expect(message, isNot(contains('subdl-secret')));
      expect(message, isNot(contains('subsource-secret')));
    });
  });

  group('Android 字幕源设置', () {
    test('registry 只构造已打开且凭据就绪的服务', () {
      expect(
        buildSubtitleProviders(SubtitleSettings()).map((source) => source.id),
        ['xunlei', 'shooter', 'subtitledb', 'gestdown', 'subtis'],
      );
      final allOff = SubtitleSettings(
        xunleiEnabled: false,
        shooterEnabled: false,
        subtitleDbEnabled: false,
        gestdownEnabled: false,
        subtisEnabled: false,
      );
      expect(buildSubtitleProviders(allOff), isEmpty);
      final sources = buildSubtitleProviders(SubtitleSettings(
        xunleiEnabled: false,
        shooterEnabled: false,
        subtitleDbEnabled: true,
        gestdownEnabled: true,
        subtisEnabled: true,
        subdlEnabled: true,
        openSubtitlesEnabled: true,
        subSourceEnabled: true,
      ));
      expect(sources.map((source) => source.id), [
        'subtitledb', 'gestdown', 'subtis',
      ]);
      final keyed = buildSubtitleProviders(SubtitleSettings(
        xunleiEnabled: false,
        shooterEnabled: false,
        subtitleDbEnabled: false,
        gestdownEnabled: false,
        subtisEnabled: false,
        subdlEnabled: true, subdlToken: 'subdl-key',
        openSubtitlesEnabled: true, openSubtitlesToken: 'open-key',
        subSourceEnabled: true, subSourceToken: 'source-key',
      ));
      expect(keyed.map((source) => source.id), [
        'subdl', 'opensubtitles', 'subsource',
      ]);
    });

    test('免密钥新增源默认开启，需密钥新增源默认关闭并出现在未启用列表', () {
      final settings = SubtitleSettings();

      expect(settings.subtitleDbEnabled, isTrue);
      expect(settings.gestdownEnabled, isTrue);
      expect(settings.subtisEnabled, isTrue);
      expect(settings.subdlEnabled, isFalse);
      expect(settings.openSubtitlesEnabled, isFalse);
      expect(settings.subSourceEnabled, isFalse);
      expect(settings.hasSubtitleDb, isTrue);
      expect(settings.hasGestdown, isTrue);
      expect(settings.hasSubtis, isTrue);
      expect(settings.hasSubdl, isFalse);
      expect(settings.hasOpenSubtitles, isFalse);
      expect(settings.hasSubSource, isFalse);
      expect(settings.hasAnyProvider, isTrue);
      expect(settings.disabledSourceIds, [
        'local',
        'http',
        'assrt',
        'subdl',
        'opensubtitles',
        'subsource',
      ]);
    });

    test('新增开关和密钥序列化往返并参与 hasAnyProvider', () {
      final settings = SubtitleSettings(
        subtitleDbEnabled: true,
        gestdownEnabled: true,
        subtisEnabled: true,
        subdlEnabled: true,
        subdlToken: ' subdl-key ',
        openSubtitlesEnabled: true,
        openSubtitlesToken: ' opensub-key ',
        subSourceEnabled: true,
        subSourceToken: ' subsource-key ',
      );
      final json = settings.toJson();

      final restored = SubtitleSettings.fromJson(jsonDecode(jsonEncode(json)));

      expect(restored.subtitleDbEnabled, isTrue);
      expect(restored.gestdownEnabled, isTrue);
      expect(restored.subtisEnabled, isTrue);
      expect(restored.subdlEnabled, isTrue);
      expect(restored.subdlToken, 'subdl-key');
      expect(restored.openSubtitlesEnabled, isTrue);
      expect(restored.openSubtitlesToken, 'opensub-key');
      expect(restored.subSourceEnabled, isTrue);
      expect(restored.subSourceToken, 'subsource-key');
      expect(restored.hasAnyProvider, isTrue);
    });

    test('token 不会自动打开服务且缺失旧字段回落关闭', () {
      final settings = SubtitleSettings(
        subdlToken: 'stored-key',
        openSubtitlesToken: 'stored-key',
        subSourceToken: 'stored-key',
      );

      expect(settings.hasSubdl, isFalse);
      expect(settings.hasOpenSubtitles, isFalse);
      expect(settings.hasSubSource, isFalse);
      final restored = SubtitleSettings.fromJson({});
      expect(restored.subdlEnabled, isFalse);
      expect(restored.openSubtitlesEnabled, isFalse);
      expect(restored.subSourceEnabled, isFalse);
    });

    test('copyWith 可独立关闭一个新增源并保留其它字段', () {
      final settings = SubtitleSettings(
        subtitleDbEnabled: true,
        subdlEnabled: true,
        subdlToken: 'key',
      ).copyWith(subtitleDbEnabled: false);

      expect(settings.hasSubtitleDb, isFalse);
      expect(settings.hasSubdl, isTrue);
      expect(settings.subdlToken, 'key');
    });

    test('五个免密钥源默认开启、旧 JSON 缺省升级开启、显式 false 持久化且需密钥源仍关', () {
      final defaults = SubtitleSettings();
      expect(
        buildSubtitleProviders(defaults).map((source) => source.id),
        ['xunlei', 'shooter', 'subtitledb', 'gestdown', 'subtis'],
      );
      expect(defaults.autoMatch, isFalse);
      expect(defaults.hasAssrt, isFalse);
      expect(defaults.hasSubdl, isFalse);
      expect(defaults.hasOpenSubtitles, isFalse);
      expect(defaults.hasSubSource, isFalse);

      final upgraded = SubtitleSettings.fromJson({'xunleiEnabled': true});
      expect(upgraded.xunleiEnabled, isTrue);
      expect(upgraded.shooterEnabled, isTrue);
      expect(upgraded.subtitleDbEnabled, isTrue);
      expect(upgraded.gestdownEnabled, isTrue);
      expect(upgraded.subtisEnabled, isTrue);
      expect(upgraded.subdlEnabled, isFalse);
      expect(upgraded.openSubtitlesEnabled, isFalse);
      expect(upgraded.subSourceEnabled, isFalse);

      final optedOut = defaults.copyWith(
        xunleiEnabled: false,
        shooterEnabled: false,
        subtitleDbEnabled: false,
        gestdownEnabled: false,
        subtisEnabled: false,
      );
      final json = optedOut.toJson();
      expect(json['xunleiEnabled'], isFalse);
      expect(json['shooterEnabled'], isFalse);
      expect(json['subtitleDbEnabled'], isFalse);
      expect(json['gestdownEnabled'], isFalse);
      expect(json['subtisEnabled'], isFalse);

      final reopened = SubtitleSettings.fromJson(jsonDecode(jsonEncode(json)));
      expect(reopened.xunleiEnabled, isFalse);
      expect(reopened.shooterEnabled, isFalse);
      expect(reopened.subtitleDbEnabled, isFalse);
      expect(reopened.gestdownEnabled, isFalse);
      expect(reopened.subtisEnabled, isFalse);
      expect(reopened.hasAnyProvider, isFalse);
      expect(buildSubtitleProviders(reopened), isEmpty);
    });
  });
}
