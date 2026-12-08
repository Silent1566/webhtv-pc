/// mpv 的音量归一滤镜。用裸滤镜名，避免传入任意 lavfi 图。
const String audioNormalizationAf = 'dynaudnorm';

/// 为对白频段做均衡，不会分离人声或改写声道布局。
// 频率、宽度和增益取自 mpvNova 的 Light / Clear / Strong（MIT）：
// https://github.com/Laskco/mpvNova/blob/c16c54b572ce2f28eecb5e5f137c1a24bc182b2c/app/src/main/java/app/mpvnova/player/AudioFilterPresets.kt#L75-L101
// 改为独立裸滤镜，从高通开始使用浮点精度，避免整数级间削波。
// 小数用 mpv 回读的 %长度%值 写法，保证精确回读校验。
enum VoiceEnhancementPreset {
  off('off', '关闭', ''),
  light(
    'light',
    '轻度',
    'highpass=f=76:p=2:r=f64,'
        'equalizer=f=180:t=q:w=%3%0.8:g=%4%-0.8,'
        'equalizer=f=360:t=q:w=%3%1.0:g=%4%-0.9,'
        'equalizer=f=1300:t=q:w=%3%1.1:g=%3%1.2,'
        'equalizer=f=2400:t=q:w=%3%0.9:g=%3%1.8,'
        'equalizer=f=3500:t=q:w=%3%0.9:g=%3%1.4,'
        'equalizer=f=6600:t=q:w=%3%1.0:g=%4%-0.3',
  ),
  standard(
    'standard',
    '标准',
    'highpass=f=82:p=2:r=f64,'
        'equalizer=f=172:t=q:w=%3%0.8:g=%4%-1.2,'
        'equalizer=f=360:t=q:w=%3%1.0:g=%4%-1.3,'
        'equalizer=f=1450:t=q:w=%3%1.1:g=%3%1.8,'
        'equalizer=f=2620:t=q:w=%3%0.9:g=%3%2.7,'
        'equalizer=f=3720:t=q:w=%3%0.9:g=%3%2.0,'
        'equalizer=f=6900:t=q:w=%3%1.0:g=%4%-0.4',
  ),
  cinemaDialogue(
    'cinemaDialogue',
    '影院对白',
    'highpass=f=88:p=2:r=f64,'
        'equalizer=f=165:t=q:w=%3%0.8:g=%4%-1.8,'
        'equalizer=f=360:t=q:w=%3%1.0:g=%4%-1.9,'
        'equalizer=f=1600:t=q:w=%3%1.1:g=%3%2.4,'
        'equalizer=f=2900:t=q:w=%3%0.9:g=%3%3.6,'
        'equalizer=f=4000:t=q:w=%3%0.9:g=%3%2.6,'
        'equalizer=f=7200:t=q:w=%3%1.0:g=%4%-0.6',
  );

  const VoiceEnhancementPreset(this.id, this.label, this._equalization);

  final String id;
  final String label;
  final String _equalization;

  static VoiceEnhancementPreset fromId(Object? raw) {
    if (raw is String) {
      final id = raw.trim().toLowerCase();
      for (final preset in values) {
        if (preset.id.toLowerCase() == id) return preset;
      }
    }
    return off;
  }

  String audioFilter({required bool normalize}) {
    if (!normalize) return _equalization;
    if (this == off) return audioNormalizationAf;
    return '$_equalization,$audioNormalizationAf';
  }
}
