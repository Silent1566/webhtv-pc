import 'film_weights.dart';

final _han = RegExp(r'[\u3400-\u9fff]');
final _retry = RegExp(
  r'^(?:那|所以)?你?(?:(?:现在|这次|这回)呢?|'
  r'(?:现在|这次|这回|刚才)?你?(?:能|可以)?'
  r'(?:知道|明白|确定|有答案|认出|看清|看出来|知道是谁|回答|再看看|再说一遍|'
  r'再讲讲|再解释一下|然后|后来|接着|怎样|怎么样|然后怎样)了?(?:吗|嘛|么|没|没有|呢|啊)?)$',
);

bool _hasDialogueEvidence(String text) => text.split('\n').any((raw) {
  final line = raw.trim();
  if (line.startsWith('[') || line.startsWith('【') || line.startsWith('♪')) {
    return false;
  }
  return _han.hasMatch(line) || RegExp(r'[A-Za-z0-9]').hasMatch(line);
});

final _inlineText = RegExp(r'“[^”]{2,}”|‘[^’]{2,}’|「[^」]{2,}」|《[^》]{2,}》|"[^"]{2,}"');

bool _hasPassage(String text) {
  // Score the whole displayed cue, including both clauses of a quotation.
  // Lines on separate subtitle tracks can carry unrelated translations.
  return text.split('\n').any((line) {
    final cue = normalizeFilmText(line);
    return cue.length >= 4 && cueWeights.classify(cue) == 'passage';
  });
}

// The intent head competes across eight topics. The evidence head groups
// text-only topics together and learns contrastive short-form requests.
// A close score alone must never authorize a frame.
({String label, bool parallel}) _decide(String q) {
  if (!_han.hasMatch(q)) return (label: 'visual', parallel: false);
  final intent = filmWeights.predict(q);
  final evidence = evidenceWeights.predict(q);
  final domain = switch (intent.label) {
    'source' || 'writing' || 'visual' => intent.label,
    _ => 'other',
  };
  final conflict = evidence.label != domain;
  final uncertain = intent.gap < 0.25;
  var label = intent.label;
  if (conflict) {
    // Only the short-form domain has paired positive and negative examples.
    // For longer requests retain an explicit request for visual evidence.
    if (evidence.label == 'other') {
      if (q.length <= 12 && evidence.gap > intent.gap) label = 'plot';
    } else if (domain == 'other' || (intent.label == 'visual' && uncertain)) {
      label = evidence.label;
    }
  }
  return (label: label, parallel: uncertain || conflict || evidence.gap < 0.25);
}

/// One evidence decision for a send. Neither model can grant capture permission.
/// Reconsider the current subtitle on each retry, never reuse a previous frame.
({String intent, bool followUp, bool needsFrame, bool readScreenText, bool parallelFallback}) resolveFilm(
  String text, {
  String previous = '',
  bool hasText = false,
  String currentText = '',
}) {
  final retry = _retry.hasMatch(normalizeFilmText(text));
  final raw = retry ? previous : text;
  // The contents of a supplied quote are evidence, not part of the request.
  final q = normalizeFilmText(raw.replaceAll(_inlineText, ''));
  if (q.isEmpty) {
    return (intent: 'chat', followUp: false, needsFrame: false, readScreenText: false, parallelFallback: false);
  }
  final decision = _decide(q);
  final label = decision.label;
  final usable = _hasDialogueEvidence(currentText);
  final topic = switch (label) {
    'source' when _inlineText.hasMatch(raw) => 'plot',
    'source' || 'writing' => 'visual',
    'line' => usable ? 'plot' : 'visual',
    'history' => hasText ? 'plot' : 'visual',
    _ => label,
  };
  final frame = topic == 'visual' &&
      !(label == 'source' && usable && _hasPassage(currentText));
  return (
    intent: retry ? 'follow' : topic,
    followUp: retry,
    parallelFallback: decision.parallel,
    needsFrame: frame,
    readScreenText: frame && (label == 'writing' || label == 'source'),
  );
}

// Keep the old projections for the offline evaluator and standalone contracts.
bool needsScreenText(String text, {String previous = ''}) =>
    resolveFilm(text, previous: previous).readScreenText;

({bool needsFrame, bool followUp, String intent}) routeFilm(
  String text, {
  String previous = '',
  bool hasText = false,
  String currentText = '',
}) {
  final r = resolveFilm(text, previous: previous, hasText: hasText, currentText: currentText);
  return (needsFrame: r.needsFrame, followUp: r.followUp, intent: r.intent);
}
