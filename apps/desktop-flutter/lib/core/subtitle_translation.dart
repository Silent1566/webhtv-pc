/// User-selected text translation. Never contacts a provider implicitly.
library;

import 'dart:convert';

import 'ai_config.dart';

const subtitleTranslationLanguages = <String, String>{
  'zh-CN': '简体中文',
  'zh-TW': '繁體中文',
  'en': 'English',
  'ja': '日本語',
  'ko': '한국어',
  'es': 'Español',
  'fr': 'Français',
  'de': 'Deutsch',
  'pt': 'Português',
  'vi': 'Tiếng Việt',
  'id': 'Bahasa Indonesia',
  'th': 'ไทย',
};

enum SubtitleTranslationProtocol {
  googleGtx,
  myMemory,
  deepL,
  custom,
  openAiResponses,
  openAiChat,
  anthropicMessages,
  geminiNative,
}

extension SubtitleTranslationProtocolDetails on SubtitleTranslationProtocol {
  String get label => switch (this) {
    SubtitleTranslationProtocol.googleGtx => 'Google GTX（公共）',
    SubtitleTranslationProtocol.myMemory => 'MyMemory（公共）',
    SubtitleTranslationProtocol.deepL => 'DeepL',
    SubtitleTranslationProtocol.custom => '自定义 /v1/translate',
    SubtitleTranslationProtocol.openAiResponses => 'OpenAI Responses',
    SubtitleTranslationProtocol.openAiChat => 'OpenAI Chat / 兼容服务',
    SubtitleTranslationProtocol.anthropicMessages => 'Anthropic Messages',
    SubtitleTranslationProtocol.geminiNative => 'Gemini Native',
  };
  String? get aiProtocol => switch (this) {
    SubtitleTranslationProtocol.openAiResponses => AiProtocol.openAiResponses,
    SubtitleTranslationProtocol.openAiChat => AiProtocol.openAiChat,
    SubtitleTranslationProtocol.anthropicMessages =>
      AiProtocol.anthropicMessages,
    SubtitleTranslationProtocol.geminiNative => AiProtocol.geminiNative,
    _ => null,
  };
  int get batchSize => switch (this) {
    SubtitleTranslationProtocol.googleGtx ||
    SubtitleTranslationProtocol.myMemory => 1,
    SubtitleTranslationProtocol.deepL => 16,
    _ => 8,
  };
}

enum SubtitleTranslationFailure {
  cancelled,
  invalidConfig,
  emptyDocument,
  invalidResponse,
  network,
  timeout,
  rateLimited,
  rejected,
  redirect,
  tooLarge,
  stale,
  exportFailed,
  applyFailed,
}

/// Only fixed diagnostics cross into UI; never include an external body or error.
class SubtitleTranslationException implements Exception {
  const SubtitleTranslationException(
    this.code, {
    this.statusCode = 0,
    this.retryAfter,
  });
  final SubtitleTranslationFailure code;
  final int statusCode;
  final Duration? retryAfter;
  String get message => switch (code) {
    SubtitleTranslationFailure.cancelled => '翻译已停止',
    SubtitleTranslationFailure.invalidConfig => '翻译服务配置不完整或不安全，请检查设置',
    SubtitleTranslationFailure.emptyDocument => '没有可翻译的文字字幕',
    SubtitleTranslationFailure.invalidResponse => '译文编号或内容不完整，未生成译轨',
    SubtitleTranslationFailure.network => '翻译请求失败，请检查所选服务与网络',
    SubtitleTranslationFailure.timeout => '翻译请求超时，可重试或停止',
    SubtitleTranslationFailure.rateLimited => '所选服务正在限流，请稍后重试；不会转发到其他服务',
    SubtitleTranslationFailure.rejected => '所选服务拒绝了请求，请检查凭据或服务额度',
    SubtitleTranslationFailure.redirect => '所选服务返回重定向，已拒绝转发字幕和凭据',
    SubtitleTranslationFailure.tooLarge => '字幕或服务响应超过安全大小上限',
    SubtitleTranslationFailure.stale => '字幕已切换或播放已结束，未写入旧译文',
    SubtitleTranslationFailure.exportFailed => '译轨导出失败，请检查所选目录权限与文件格式',
    SubtitleTranslationFailure.applyFailed => '译轨挂载失败，请重新选择字幕轨',
  };
  @override
  String toString() => 'SubtitleTranslationException: ${code.name}';
}

class SubtitleTranslationServiceConfig {
  const SubtitleTranslationServiceConfig({
    required this.id,
    required this.name,
    required this.protocol,
    this.endpoint = '',
    this.apiKey = '',
    this.model = '',
    this.userAgent = '',
  });
  final String id, name, endpoint, apiKey, model, userAgent;
  final SubtitleTranslationProtocol protocol;

  factory SubtitleTranslationServiceConfig.fromAi(AiConfig config) {
    final safe = config.sanitized();
    final protocol = switch (safe.protocol) {
      AiProtocol.openAiChat => SubtitleTranslationProtocol.openAiChat,
      AiProtocol.anthropicMessages =>
        SubtitleTranslationProtocol.anthropicMessages,
      AiProtocol.geminiNative => SubtitleTranslationProtocol.geminiNative,
      _ => SubtitleTranslationProtocol.openAiResponses,
    };
    return SubtitleTranslationServiceConfig(
      id: 'current-ai',
      name: '当前 AI 配置（只读）',
      protocol: protocol,
      endpoint: safe.endpoint,
      apiKey: safe.apiKey,
      model: safe.model,
      userAgent: safe.customUserAgent,
    );
  }

  String get effectiveEndpoint {
    if (endpoint.trim().isNotEmpty) return endpoint.trim();
    return switch (protocol) {
      SubtitleTranslationProtocol.googleGtx =>
        'https://translate.googleapis.com/translate_a/single',
      SubtitleTranslationProtocol.myMemory =>
        'https://api.mymemory.translated.net/get',
      SubtitleTranslationProtocol.deepL =>
        apiKey.trim().endsWith(':fx')
            ? 'https://api-free.deepl.com/v2/translate'
            : 'https://api.deepl.com/v2/translate',
      SubtitleTranslationProtocol.custom => '',
      _ => AiProtocol.defaultEndpoint(protocol.aiProtocol!),
    };
  }

  String get effectiveModel {
    if (model.trim().isNotEmpty) return model.trim();
    return switch (protocol) {
      SubtitleTranslationProtocol.openAiChat ||
      SubtitleTranslationProtocol.openAiResponses => 'gpt-4.1-mini',
      SubtitleTranslationProtocol.anthropicMessages => 'claude-haiku-4-5',
      SubtitleTranslationProtocol.geminiNative => 'gemini-2.5-flash-lite',
      _ => '',
    };
  }

  AiConfig get aiConfig => AiConfig(
    enabled: true,
    protocol: protocol.aiProtocol ?? AiProtocol.defaultProtocol,
    endpoint: effectiveEndpoint,
    apiKey: apiKey.trim(),
    model: effectiveModel,
    customUserAgent: userAgent,
  );
  Uri? get endpointUri => Uri.tryParse(effectiveEndpoint);

  String? get validationError {
    final uri = endpointUri;
    if (id.isEmpty ||
        name.trim().isEmpty ||
        name.length > 80 ||
        _hasControls(name)) {
      return '请填写服务名称（最多 80 字）';
    }
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        !['https', 'http'].contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        RegExp(r'\s').hasMatch(effectiveEndpoint)) {
      return '请输入不含凭据、查询参数或片段的 HTTP(S) 服务地址';
    }
    if (uri.scheme == 'http' && !_localHttpHost(uri.host)) {
      return '公网服务必须使用 HTTPS；HTTP 仅允许本机或局域网 IP';
    }
    if (_hasControls(apiKey) ||
        apiKey.codeUnits.any((c) => c > 126) ||
        apiKey.length > 4096) {
      return '凭据只能包含可打印 ASCII 字符';
    }
    if ((protocol.aiProtocol != null ||
            protocol == SubtitleTranslationProtocol.deepL) &&
        apiKey.trim().isEmpty) {
      return '该服务需要 API Key';
    }
    if (_hasControls(effectiveModel) || effectiveModel.length > 256) {
      return '模型名称不合法';
    }
    if (_hasControls(userAgent) ||
        userAgent.codeUnits.any((c) => c > 126) ||
        userAgent.length > 512) {
      return '自定义 User-Agent 不合法，请修正来源 AI 配置或改用独立服务';
    }
    return null;
  }

  bool get isReady => validationError == null;
  String get recipient => '$name · ${endpointUri?.host ?? '未配置地址'}';

  SubtitleTranslationServiceConfig copyWith({
    String? id,
    String? name,
    SubtitleTranslationProtocol? protocol,
    String? endpoint,
    String? apiKey,
    String? model,
    String? userAgent,
  }) => SubtitleTranslationServiceConfig(
    id: id ?? this.id,
    name: name ?? this.name,
    protocol: protocol ?? this.protocol,
    endpoint: endpoint ?? this.endpoint,
    apiKey: apiKey ?? this.apiKey,
    model: model ?? this.model,
    userAgent: userAgent ?? this.userAgent,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'protocol': protocol.name,
    'endpoint': endpoint,
    if (apiKey.isNotEmpty) 'apiKey': apiKey,
    if (model.isNotEmpty) 'model': model,
    if (userAgent.isNotEmpty) 'userAgent': userAgent,
  };
  static SubtitleTranslationServiceConfig? fromJson(Object? value) {
    if (value is! Map) return null;
    final matching = SubtitleTranslationProtocol.values.where(
      (p) => p.name == value['protocol'],
    );
    if (matching.isEmpty ||
        value['id'] is! String ||
        value['name'] is! String) {
      return null;
    }
    String string(String key) =>
        value[key] is String ? value[key] as String : '';
    final config = SubtitleTranslationServiceConfig(
      id: string('id'),
      name: string('name'),
      protocol: matching.first,
      endpoint: string('endpoint'),
      apiKey: string('apiKey'),
      model: string('model'),
      userAgent: string('userAgent'),
    );
    return config.id.isEmpty || config.id == 'current-ai' ? null : config;
  }

  @override
  String toString() => 'SubtitleTranslationServiceConfig(${protocol.name})';
}

bool _hasControls(String value) =>
    value.codeUnits.any((c) => c < 32 || c == 127);
bool _localHttpHost(String host) {
  if (host == 'localhost' || host == '::1') return true;
  final parts = host.split('.').map(int.tryParse).toList();
  if (parts.length != 4 || parts.any((p) => p == null || p < 0 || p > 255)) {
    return false;
  }
  return parts[0] == 127 ||
      parts[0] == 10 ||
      (parts[0] == 192 && parts[1] == 168) ||
      (parts[0] == 172 && parts[1]! >= 16 && parts[1]! <= 31);
}

const subtitleTranslationPresets = <SubtitleTranslationServiceConfig>[
  SubtitleTranslationServiceConfig(
    id: 'google-gtx',
    name: 'Google GTX（公共）',
    protocol: SubtitleTranslationProtocol.googleGtx,
  ),
  SubtitleTranslationServiceConfig(
    id: 'mymemory',
    name: 'MyMemory（公共）',
    protocol: SubtitleTranslationProtocol.myMemory,
  ),
  SubtitleTranslationServiceConfig(
    id: 'deepl',
    name: 'DeepL',
    protocol: SubtitleTranslationProtocol.deepL,
  ),
];

class SubtitleTranslationSettings {
  SubtitleTranslationSettings({
    this.selectedServiceId = '',
    this.targetLanguage = 'zh-CN',
    List<SubtitleTranslationServiceConfig> services = const [],
  }) : services = List.unmodifiable(services);
  final String selectedServiceId, targetLanguage;
  final List<SubtitleTranslationServiceConfig> services;
  List<SubtitleTranslationServiceConfig> available(AiConfig global) {
    final configs = <String, SubtitleTranslationServiceConfig>{
      'current-ai': SubtitleTranslationServiceConfig.fromAi(global),
      for (final config in subtitleTranslationPresets) config.id: config,
      for (final config in services) config.id: config,
    };
    return List.unmodifiable(configs.values);
  }

  SubtitleTranslationSettings copyWith({
    String? selectedServiceId,
    String? targetLanguage,
    List<SubtitleTranslationServiceConfig>? services,
  }) => SubtitleTranslationSettings(
    selectedServiceId: selectedServiceId ?? this.selectedServiceId,
    targetLanguage: targetLanguage ?? this.targetLanguage,
    services: services ?? this.services,
  );
  Map<String, Object?> toJson() => {
    'version': 1,
    'selectedServiceId': selectedServiceId,
    'targetLanguage': targetLanguage,
    'services': services.map((s) => s.toJson()).toList(),
  };
  factory SubtitleTranslationSettings.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('invalid translation settings');
    }
    final language = value['targetLanguage'];
    final services = <String, SubtitleTranslationServiceConfig>{};
    if (value['services'] is List) {
      for (final raw in (value['services'] as List).take(64)) {
        final config = SubtitleTranslationServiceConfig.fromJson(raw);
        if (config != null) services[config.id] = config;
      }
    }
    return SubtitleTranslationSettings(
      selectedServiceId: value['selectedServiceId'] is String
          ? value['selectedServiceId'] as String
          : '',
      targetLanguage: subtitleTranslationLanguages.containsKey(language)
          ? language as String
          : 'zh-CN',
      services: services.values.toList(),
    );
  }
  @override
  String toString() => 'SubtitleTranslationSettings($targetLanguage)';
}

/// Numbered JSON is untrusted: reject missing, duplicate, unknown and blank IDs.
List<String> decodeSubtitleTranslationSegments(Object? raw, int expected) {
  if (raw is! List || raw.length != expected) {
    throw const SubtitleTranslationException(
      SubtitleTranslationFailure.invalidResponse,
    );
  }
  final result = List<String?>.filled(expected, null);
  for (final segment in raw) {
    if (segment is! Map ||
        segment.length != 2 ||
        !segment.containsKey('id') ||
        segment['text'] is! String) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.invalidResponse,
      );
    }
    final rawId = segment['id'];
    final id = rawId is int
        ? rawId
        : (rawId is String ? int.tryParse(rawId) : null);
    final text = (segment['text'] as String).trim();
    if (id == null ||
        '$id' != '$rawId' ||
        id < 1 ||
        id > expected ||
        result[id - 1] != null ||
        text.isEmpty ||
        text.contains('\u0000') ||
        utf8.encode(text).length > 65536) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.invalidResponse,
      );
    }
    result[id - 1] = text;
  }
  return result.cast<String>();
}
