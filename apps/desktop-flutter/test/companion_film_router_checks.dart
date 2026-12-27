// Standalone contract checks: no Flutter, playback, configuration or I/O fixtures.
import 'dart:io';

import 'package:webhtv_pc/services/companion/film_router.dart';
import 'package:webhtv_pc/services/companion/film_weights.dart';

void main() {
  var checks = 0;
  final errors = <String>[];
  void check(
    String text,
    String intent, {
    String previous = '',
    bool hasText = false,
    String currentText = '',
    bool frame = false,
    bool follow = false,
  }) {
    final actual = routeFilm(
      text, previous: previous, hasText: hasText, currentText: currentText,
    );
    final expected = (needsFrame: frame, followUp: follow, intent: intent);
    checks++;
    if (actual != expected) {
      errors.add('$previous → $text (text=$hasText): $actual != $expected');
    }
  }

  final training = evidenceTraining.values.expand((rows) => rows).map(normalizeFilmText).toSet();
  void heldOut(String question) {
    if (training.contains(normalizeFilmText(question))) errors.add('training leakage: $question');
  }

  // Leave all short forms out of training. Contrast identification with
  // interpretation, credits and a question that already includes the text.
  for (final question in [
    '这首诗是什么',
    '这首诗叫什么',
    '这首词是什么',
    '刚才他念的这首诗叫啥',
    '那首诗叫什么名字',
    '这段古文是什么',
    '这篇文章叫什么',
    '这首词叫啥',
    '这首诗是啥诗',
    '这一首是什么诗',
    '这是什么诗',
    '这首诗词叫什么名字',
    '这段引文是什么',
    '这首古诗是什么',
    '刚才读的诗叫什么',
    '这段唱词叫什么',
    '这首诗的题目是什么',
    '这首诗的名字是什么',
    '刚才那一首叫什么',
    '这是什么篇目',
  ]) {
    heldOut(question);
    for (final cue in ['', '我今天去看他了']) {
      final r = resolveFilm(question, currentText: cue, hasText: cue.isNotEmpty);
      if (!r.needsFrame || !r.readScreenText) errors.add('missing text: $question');
      checks++;
    }
  }
  for (final question in [
    '这首诗的含义是什么',
    '这首诗作者是谁',
    '这段台词是什么意思',
    '这句歌词是什么意思',
    '这首背景歌曲叫什么',
    '这部影片叫什么名字',
    '那首诗是谁送的',
    '这首诗讲的什么意思',
    '她为什么念这首诗',
    '这段话的意思是什么',
    '这首诗的背景是什么',
    '这首诗是什么朝代的',
    '“春眠不觉晓”这首诗是什么',
    '这本书是谁写的',
    '这首诗好不好',
    '这是一首诗吗',
    '现在几点',
    '主角一开始拿的是什么东西',
  ]) {
    heldOut(question);
    final r = resolveFilm(question);
    if (r.needsFrame || r.readScreenText) errors.add('unnecessary frame: $question');
    checks++;
  }

  final uncertain = resolveFilm('这首诗作者是谁');
  final confident = resolveFilm('他们为什么要分开？');
  if (!uncertain.parallelFallback || uncertain.needsFrame || confident.parallelFallback) {
    errors.add('parallel fallback is independent of capture');
  }
  checks += 2;

  // Check both cue states. History must not turn a fresh question into a retry.
  for (final hasText in [false, true]) {
    // Finding a source needs evidence, not a particular spelling or genre.
    for (final question in [
      '这是那首诗词的句子',
      '这是哪首诗词的句子',
      '帮我认一下这段原文',
      '这两行出自哪里',
      '他说的这一段是引用谁的',
      '这段摘自哪本书',
      '这句出自哪部电影',
      '这行字是哪个作品里的',
      '这是那本小说里的话',
      '这段话的出处能帮我查下吗',
    ]) {
      check(question, 'visual', hasText: hasText, frame: true);
      check('现在呢？', 'follow', previous: question, hasText: hasText,
          frame: true, follow: true);
      if (!needsScreenText(question) || !needsScreenText('现在呢？', previous: question)) {
        errors.add('missing reading request: $question');
      }
      checks += 2;
    }
    for (final question in [
      '为什么他要背这段诗',
      '书信是谁送来的',
      '她写这段话有什么用意',
      '他们什么时候认识的',
      '这本书是谁写的',
      '这首歌好听吗',
      '“月落乌啼霜满天”出自哪里',
      '《春晓》是哪位作者写的',
      '谁是这部电影的导演',
    ]) {
      final route = routeFilm(question, hasText: hasText);
      if (route.needsFrame || needsScreenText(question)) {
        errors.add('unnecessary frame or OCR: $question');
      }
      checks++;
    }
    check('这是什么词？', 'plot', hasText: hasText);
    check('这是什么词性？', 'plot', hasText: hasText);
    check('这是哪个词语？', 'plot', hasText: hasText);
    check('这个词的词性是什么？', 'plot', hasText: hasText);
    check('这是什么诗词，谁写的？', 'visual', hasText: hasText, frame: true);
    for (final q in ['这是什么诗词', '这是哪首诗？', '这句诗出自哪里', '他念的是哪一首古诗', '这首词叫什么名字']) {
      check(q, 'visual', hasText: hasText, previous: '谁送的诗？', frame: true);
    }
    check('这是那首诗', 'visual', hasText: hasText, frame: true);
    check('现在呢？', 'follow', previous: '这是那首诗', hasText: hasText, follow: true, frame: true);
    check('这是那首歌', 'metadata', hasText: hasText);
    check('这是那首诗吗？', 'plot', hasText: hasText);
    check('现在呢？', 'follow', previous: '这是什么诗词', hasText: hasText, follow: true, frame: true);
    check('这首诗是谁送的？', 'plot', hasText: hasText);
    check('为什么要写这首诗？', 'plot', hasText: hasText);
    for (final q in ['谁送的诗？', '谁送的', '结局怎么样？', '前面发生了什么？', '他们为什么要分开？']) {
      check(q, 'plot', hasText: hasText);
    }
    // Authorship, motives and past events are not requests to read or view.
    check('剧本是谁写的？', 'metadata', hasText: hasText);
    check('这首诗是谁写的？', 'plot', hasText: hasText);
    check('前面讲了什么？', 'plot', hasText: hasText);
    check('上一集男主在做什么？', 'plot', hasText: hasText);
    check('他为什么手里拿着那把刀？', 'plot', hasText: hasText);
    check('现在那两个人在干什么？', 'visual', hasText: hasText, frame: true);
    check('屏幕上这句台词写了什么？', 'visual', hasText: hasText, frame: true);
    check('右边那个人正在干嘛？', 'visual', hasText: hasText, frame: true);
    check('刚才说了啥？', hasText ? 'plot' : 'visual', hasText: hasText, frame: !hasText);
    check('这次呢', 'follow', previous: '他说了什么？', hasText: hasText,
        follow: true, frame: !hasText);
    check('这部电影的导演是谁？', 'metadata', hasText: hasText);
    check('有幕后花絮吗？', 'metadata', hasText: hasText);
    check('我看得好难过啊', 'chat', hasText: hasText);
    check('他为什么这么伤心？', 'plot', hasText: hasText);
    for (final q in [
      '左边的人手里拿着什么？',
      '左边的人手里拿什么',
      '右边那个人正在做什么动作？',
      '屏幕上的字写了什么？',
      '画面里有几个人？',
      '门口牌子上写的啥',
      '她穿的衣服是什么颜色？',
    ]) {
      check(q, 'visual', hasText: hasText, previous: '谁送的？', frame: true);
    }
    check('现在知道了吗？', 'follow', previous: '谁送的诗？', hasText: hasText, follow: true);
    check(' 现在 知道了 吗 ? ', 'follow', previous: '谁送的', hasText: hasText, follow: true);
    check('现在呢？', 'follow', previous: '左边的人手里拿什么', hasText: hasText,
        follow: true, frame: true);
    check('之前那封信是谁送的？', 'plot', previous: '画面里是什么？', hasText: hasText);
  }
  check('刚才说了什么？', 'plot', hasText: true);
  check('刚才说了什么？', 'visual', frame: true);
  check('现在知道了吗？', 'chat', previous: '  ');
  check('  ', 'chat', previous: '她拿着什么');

  // A current, useful verse changes the frame decision, not the intent.
  for (final (question, cue) in [
    ('这是什么诗词', '床前明月光'),
    ('这是那首诗词的句子', '床前明月光'),
    ('这两行出自哪里', '我有一所房子，面朝大海，春暖花开。'),
    ('这是哪首诗？', '明月几时有'),
    ('这是那首诗', '明月几时有'),
    ('这句诗出自哪里', '春眠不觉晓'),
    ('这是什么诗词，谁写的？', '海上生明月'),
    ('这是什么诗词', '空山新雨后，天气晚来秋。'),
    ('这是哪首诗？', '你怎么来了\n白日依山尽\n黄河入海流'),
  ]) {
    check(question, 'visual', hasText: true, currentText: cue);
  }
  const singleVerses = [
    '道是无晴却有晴',
    '“道是无情却有晴。”',
    '寒江浮暮雪',
    '疏钟遥落碧云边，',
  ];
  for (final cue in singleVerses) {
    check('这是什么诗词', 'visual', hasText: true, currentText: cue);
    check('现在呢？', 'follow', previous: '这是哪首诗？', hasText: true,
        currentText: cue, follow: true);
  check('请看一下当前画面，这是哪首诗？', 'visual', hasText: true,
      currentText: cue, frame: true);
  }
  for (final cue in [
    '',
    '你怎么来了',
    '这只是前一句对白',
    '请把门关上，等会再出发。',
    '楼下有人等',
    '去车站买两张票',
    '晚风有点冷',
    '明月被乌云遮住',
    '明月去书店买书',
    '故乡交通不方便',
    '明天我要早点去上班，你自己记得把门锁好。',
    '请你先坐在这里等我，我们等会一起回家。',
    '今天的会议推迟到下午，大家不要迟到。',
  ]) {
    check('这是什么诗词', 'visual', hasText: true, currentText: cue, frame: true);
    check('现在呢？', 'follow', previous: '这是哪首诗？', hasText: true,
        currentText: cue, follow: true, frame: true);
  }
  check('现在呢？', 'follow', previous: '这是哪首诗？', hasText: true,
      currentText: '明月几时有', follow: true);
  check('请看一下当前画面，这是哪首诗？', 'visual', hasText: true,
      currentText: '海上生明月', frame: true);
  check('屏幕上这句诗出自哪里？', 'visual', hasText: true,
      currentText: '床前明月光', frame: true);
  check('这句台词是什么？', 'plot', hasText: true, currentText: '你怎么来了');
  check('这句台词是什么？', 'visual', hasText: true, frame: true);
  check('这句台词是什么？', 'visual', hasText: true,
      currentText: '[音乐]', frame: true);
  check('现在呢？', 'follow', previous: '这句台词是什么？', hasText: true,
      currentText: '你怎么来了', follow: true);
  check('现在呢？', 'follow', previous: '这句台词是什么？', hasText: true,
      follow: true, frame: true);
  check('屏幕上这句台词写了什么？', 'visual', hasText: true,
      currentText: '你怎么来了', frame: true);

  for (final q in ['屏幕上的字写了什么？', '路牌上写什么？', '这块牌子写什么？', '读一下硬字幕', '招牌上写的啥']) {
    check(q, 'visual', hasText: true, currentText: '你回来了', frame: true);
    if (!needsScreenText(q) || !needsScreenText('现在呢？', previous: q)) {
      errors.add('screen text question suppressed by dialogue');
    }
    checks += 2;
  }
  for (final q in ['她穿的衣服是什么颜色？', '这首诗是谁写的？', '画面里有几个人？', '谁送的诗？']) {
    if (needsScreenText(q)) errors.add('ordinary question requested OCR');
    checks++;
  }

  void checkVerseReading(String text, bool expected, {String previous = ''}) {
    checks++;
    if (needsScreenText(text, previous: previous) != expected) {
      errors.add('$previous → $text: verse reading expected $expected');
    }
  }
  checkVerseReading(' 这句诗 出自哪里？ ', true);
  checkVerseReading('这是什么诗词，谁写的？', true);
  checkVerseReading('屏幕上这是哪首诗？', true);
  checkVerseReading('这是那首诗', true);
  checkVerseReading('这是那首诗吗？', false);
  checkVerseReading('现在呢？', true, previous: '这是那首诗');
  checkVerseReading('现在呢？', true, previous: '这是什么诗词？');
  checkVerseReading('现在呢？', false, previous: '这首诗是谁写的？');
  checkVerseReading('这是什么词语？', false, previous: '哪首诗？');
  checkVerseReading('这首诗是谁写的？', false);
  checkVerseReading('这句台词是什么？', false);
  checkVerseReading('这段剧情讲什么？', false);

  // companion_v1_checks: unknown English, including seek and degraded capture.
  for (final q in [
    'at 6000?', 'now?', 'next', 'again', 'Which line?', 'What is written?',
    'Who?', 'obsolete', 'duplicate', 'current', 'hello',
  ]) {
    check(q, 'visual', frame: true, hasText: true, previous: 'Who?');
  }
  if (errors.isNotEmpty) throw StateError(errors.join('\n'));
  stdout.writeln('PASS $checks film routing checks');
}
