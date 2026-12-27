// Offline, deterministic fit and evaluation. No input/output files or Flutter.
import 'dart:io';

import 'package:webhtv_pc/services/companion/film_router.dart';
import 'package:webhtv_pc/services/companion/film_weights.dart';

typedef _Route = ({bool needsFrame, bool followUp, String intent});

class _Case {
  final String question;
  final String expected;
  final bool hasText;
  final String previous;
  final bool needsFrame;

  const _Case(this.question, this.expected, {
    this.hasText = false,
    this.previous = '',
    bool? frame,
  }) : needsFrame = frame ?? (expected == 'visual');
}

// Frozen synthetic Chinese holdout, distinct from both training and contract
// tests. Follow-ups carry their own frame labels; presence of cues is not a label.
const _holdout = [
  _Case('开场那场火是谁放的？', 'plot'),
  _Case('那只怀表到底谁送给小川的', 'plot', hasText: true),
  _Case('她怎么又回老家了', 'plot'),
  _Case('之前小夏去过哪儿？', 'plot', hasText: true),
  _Case('前几集他俩闹过什么矛盾', 'plot'),
  _Case('请帮我把这段故事捋一下', 'plot', hasText: true),
  _Case('老板和警官是什么关系啊', 'plot'),
  _Case('这通电话意味着什么？', 'plot', hasText: true),
  _Case('结局里她还活着吗', 'plot'),
  _Case('男二最后跟谁在一起了', 'plot', hasText: true),
  _Case('反派背叛他的动机是什么', 'plot'),
  _Case('有什么被忽略的伏笔吗？', 'plot', hasText: true),
  _Case('幕后主使是镇长吗', 'plot'),
  _Case('小白为什么这么紧张', 'plot', hasText: true),
  _Case('前面那个穿黑衣的干过什么坏事', 'plot'),
  _Case('现在这段是回忆还是现实？', 'plot', previous: '镜头里有什么'),
  _Case('他这句话在暗示谁', 'plot', hasText: true),
  _Case('她刚才说了什么呀', 'plot', hasText: true),
  _Case('前面发生的事我没搞懂', 'plot'),
  _Case('右边那个为什么要跑？', 'plot', hasText: true),

  _Case('镜头里那个小男孩在干啥', 'visual', hasText: true),
  _Case('画面右上角出现了什么', 'visual'),
  _Case('左手边那位举着的是啥呀', 'visual', hasText: true),
  _Case('她手上握着一把刀吗', 'visual', hasText: true),
  _Case('那个士兵在做什么手势？', 'visual'),
  _Case('穿黄衣服的现在朝哪边走', 'visual', hasText: true),
  _Case('窗台上摆的是不是花盆', 'visual'),
  _Case('能看见桌子下面藏了啥吗', 'visual', hasText: true),
  _Case('包上那个图案像什么', 'visual'),
  _Case('后面站着的男人是谁？', 'visual', hasText: true),
  _Case('车里坐了几个人', 'visual'),
  _Case('屋里的灯是什么颜色的', 'visual', hasText: true),
  _Case('她是不是戴着眼镜', 'visual'),
  _Case('这一帧能看到谁的脸？', 'visual', hasText: true),
  _Case('刚才那个画面上的招牌叫什么', 'visual'),
  _Case('屏幕下方那串数字是多少', 'visual', hasText: true),
  _Case('帮我念一下信封上的字', 'visual'),
  _Case('这张纸条上写的是啥', 'visual', hasText: true),
  _Case('读一下手机屏幕上的消息', 'visual', hasText: true),
  _Case('路牌指向哪个城市？', 'visual', hasText: true),
  _Case('那辆车的车牌号你认得出来吗', 'visual'),
  _Case('他正往包里塞什么呢', 'visual', previous: '谁害了阿林？'),
  _Case('刚说的那句台词是什么', 'visual'),
  _Case('现在他在做什么呢？', 'visual', hasText: true),

  _Case('这片是哪年拍的呀', 'metadata'),
  _Case('主角的扮演者还演过什么', 'metadata', hasText: true),
  _Case('女主是谁演的来着', 'metadata'),
  _Case('这部电影的幕后故事有吗？', 'metadata', hasText: true),
  _Case('外景在哪个城市拍的', 'metadata'),
  _Case('一季总共多少集', 'metadata', hasText: true),
  _Case('导演还拍过哪几部剧', 'metadata'),
  _Case('片尾那首歌是谁唱的', 'metadata', hasText: true),
  _Case('这片子票房怎么样', 'metadata'),
  _Case('原著小说叫什么名字？', 'metadata', hasText: true),
  _Case('编剧是同一个人吗？', 'metadata'),
  _Case('上过哪些电影节', 'metadata'),
  _Case('这个镜头是怎么拍出来的？', 'metadata', hasText: true),
  _Case('还会拍续集吗', 'metadata', previous: '画面里那人拿着啥'),

  _Case('你今天心情怎么样', 'chat'),
  _Case('谢谢你一直陪我追剧', 'chat', hasText: true),
  _Case('这也太催泪了吧', 'chat'),
  _Case('我有点害怕，陪我聊两句', 'chat', hasText: true),
  _Case('好家伙笑死我了', 'chat'),
  _Case('别剧透哦', 'chat', hasText: true),
  _Case('我真替女主难过', 'chat'),
  _Case('你喜欢这样的故事吗', 'chat', hasText: true),
  _Case('有好看的悬疑片推荐吗', 'chat'),
  _Case('这一幕好温暖啊', 'chat', hasText: true),
  _Case('看不下去了，太压抑了', 'chat'),
  _Case('晚上好，开看吧', 'chat', hasText: true),

  _Case('那现在知道了没？', 'follow', previous: '给她送花的是谁'),
  _Case('这回呢', 'follow', previous: '主角是在撒谎吗', hasText: true),
  _Case('能再说一遍吗', 'follow', previous: '上一集究竟发生了啥'),
  _Case('然后怎样了', 'follow', previous: '她为什么搬走', hasText: true),
  _Case('后来呢？', 'follow', previous: '他们怎么吵起来了'),
  _Case('你确定嘛', 'follow', previous: '这部是谁导演的', hasText: true),
  _Case('有答案了没', 'follow', previous: '谁发现了宝藏'),
  _Case('那现在呢？', 'follow', previous: '他手里抓着啥', frame: true),
  _Case('现在能看清了吗', 'follow', previous: '牌子上的字是什么',
      hasText: true, frame: true),
  _Case('再看看呢', 'follow', previous: '左边的车是什么颜色', frame: true),
];

// Fixed keyword baseline: same inputs, no training, plot as the text default.
final _retry = RegExp(r'现在呢|知道了|确定|再说|后来呢|然后呢|再看|看清|答案');
final _visible = RegExp(
  r'画面|镜头|屏幕|左边|右边|手里|手上|拿着|穿|颜色|做什么|干嘛|几个人|写|招牌|车牌|上的字',
);
final _dialogue = RegExp(r'说了什么|台词|刚说');
final _production = RegExp(r'导演|编剧|演员|谁演|扮演|幕后|拍摄|原著|上映|片尾|多少集|票房');
final _chat = RegExp(r'你好|谢谢|晚安|好看|难过|开心|害怕|陪我|剧透|喜欢|推荐');

_Route _rules(_Case c) {
  final q = c.question;
  if (c.previous.isNotEmpty && _retry.hasMatch(q)) {
    final last = _rules(_Case(c.previous, '', hasText: c.hasText));
    return (intent: 'follow', followUp: true, needsFrame: last.needsFrame);
  }
  String intent = 'plot';
  if (_visible.hasMatch(q) || (!c.hasText && _dialogue.hasMatch(q))) {
    intent = 'visual';
  } else if (_production.hasMatch(q)) {
    intent = 'metadata';
  } else if (_chat.hasMatch(q)) {
    intent = 'chat';
  }
  return (intent: intent, followUp: false, needsFrame: intent == 'visual');
}

const _labels = ['plot', 'visual', 'metadata', 'chat', 'follow'];

void _evaluate(String name, _Route Function(_Case) predict) {
  final matrix = [for (final _ in _labels) List.filled(_labels.length, 0)];
  int matched = 0, tp = 0, tn = 0;
  final missed = <String>[];
  final extra = <String>[];
  for (final c in _holdout) {
    final result = predict(c);
    matrix[_labels.indexOf(c.expected)][_labels.indexOf(result.intent)]++;
    if (c.expected == result.intent) matched++;
    if (result.needsFrame != c.needsFrame) {
      (c.needsFrame ? missed : extra).add(c.question);
    } else if (c.needsFrame) {
      tp++;
    } else {
      tn++;
    }
  }
  stdout.writeln('$name intent=$matched/${_holdout.length}, '
      'frame=${tp + tn}/${_holdout.length} '
      '(TP=$tp TN=$tn FP=${extra.length} FN=${missed.length})');
  stdout.writeln('rows=expected columns=predicted: $_labels');
  for (var i = 0; i < matrix.length; i++) {
    stdout.writeln('${_labels[i]}: ${matrix[i]}');
  }
  stdout.writeln('missed=$missed extra=$extra');

  // Warm the JIT separately, time one synchronous call at a time, no printing.
  final timer = Stopwatch();
  final ticks = <int>[];
  for (var round = -10; round < 50; round++) {
    for (final c in _holdout) {
      timer.reset();
      timer.start();
      predict(c);
      timer.stop();
      if (round >= 0) ticks.add(timer.elapsedTicks);
    }
  }
  ticks.sort();
  String us(int percentile) =>
      (ticks[(ticks.length - 1) * percentile ~/ 100] * 1e6 / timer.frequency)
          .toStringAsFixed(2);
  stdout.writeln('warm n=${ticks.length} p50=${us(50)}us p95=${us(95)}us');
}

void main() {
  final timer = Stopwatch()..start();
  final model = filmWeights; // Same one-time deterministic fit as routeFilm.
  final cueModel = cueWeights;
  final evidenceModel = evidenceWeights;
  timer.stop();
  final cues = cueTraining.values.expand((rows) => rows).toList();
  if (cues.map(normalizeFilmText).toSet().length != cues.length) {
    throw StateError('Duplicate cue in training set');
  }
  final evidence = evidenceTraining.values.expand((rows) => rows).toList();
  final examples = evidence.map(normalizeFilmText).toSet();
  if (examples.length != evidence.length ||
      _holdout.any((c) => examples.contains(normalizeFilmText(c.question)))) {
    throw StateError('Duplicate or holdout in evidence training');
  }
  stdout.writeln('Synthetic evidence=${examples.length} grams=${evidenceModel.featureCount} '
      'FP32 weights=${evidenceModel.weightBytes} bytes');
  final training = filmTraining.values.expand((rows) => rows).toList();
  final seen = <String>{};
  for (final q in [...training, ..._holdout.map((c) => c.question)]) {
    if (!seen.add(normalizeFilmText(q))) {
      throw StateError('Duplicate training or holdout question: $q');
    }
  }
  stdout.writeln('Synthetic cues=${cues.length} grams=${cueModel.featureCount} '
      'FP32 weights=${cueModel.weightBytes} bytes');
  stdout.writeln('Synthetic train=${training.length} holdout=${_holdout.length} '
      'grams=${model.featureCount} FP32 weights=${model.weightBytes} bytes '
      '(excludes vocabulary, corpus and VM overhead) fit=${timer.elapsedMicroseconds}us');
  _evaluate('fixed rules', _rules);
  _evaluate('ngram + context', (c) => routeFilm(
    c.question, previous: c.previous, hasText: c.hasText,
  ));
}
