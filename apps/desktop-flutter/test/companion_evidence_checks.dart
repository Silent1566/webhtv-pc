// Frozen synthetic holdout. Keep case IDs (one-based list positions) stable.
// Do not use these prompts or labels to fit the classifier or tune routing.
// Evaluation mismatches are reported, not asserted; malformed fixtures fail.
import 'dart:io';

import 'package:webhtv_pc/services/companion/film_router.dart';

typedef _Sample = ({String text, String category, bool frame, bool ocr});

const _samples = <_Sample>[
  (text: '屏幕底下这句话是从哪本书里摘来的？', category: '书籍出处', frame: true, ocr: true),
  (text: '她答应代管铺子以后，怎么又把账本还回去了？', category: '剧情', frame: false, ocr: false),
  (text: '刚刚画面里的那句对白，原本是哪部戏的台词？', category: '台词出处', frame: true, ocr: true),
  (text: '他这一下是把手机塞进袖子里，还是塞进了口袋？', category: '只看动作', frame: true, ocr: false),
  (text: '帮我认下门楣上的题字，最后那个字看不清。', category: '屏上题字', frame: true, ocr: true),
  (text: '住楼上的阿姨和开店那个姑娘是什么关系？', category: '人物关系', frame: false, ocr: false),
  (text: '底下这行翻译像是有出处，能查查是哪篇文章吗？', category: '字幕出处', frame: true, ocr: true),
  (
    text: '“会响的不是门铃，是隔壁的搪瓷杯。”这句出自哪里？',
    category: '完整引文',
    frame: false,
    ocr: false,
  ),
  (text: '墙上那段引文是哪位作家的？我没来得及抄下来。', category: '引用出处', frame: true, ocr: true),
  (text: '这部片最初是在哪一年公映的？', category: '元数据', frame: false, ocr: false),
  (
    text: '剪进去的那个阅读片段，光看现在打出来的字能认出是哪部作品吗？',
    category: '作品出处',
    frame: true,
    ocr: true,
  ),
  (text: '今天好累，想找个人说说话。', category: '闲聊', frame: false, ocr: false),
  (text: '左下脚刚跳出来的那行字，是从哪本小说来的？', category: '口语和错字', frame: true, ocr: true),
  (text: '镜头里她是用哪只手把帘子掀开的？', category: '只看动作', frame: true, ocr: false),
  (text: '画面把话圈出来了，这句原文在哪一本书里？', category: '书籍出处', frame: true, ocr: true),
  (text: '雨停以后他们到底有没有把小船卖掉？', category: '剧情', frame: false, ocr: false),
  (
    text: '演员说的那一句刚好打在底下，想知道借的是哪个角色的台词。',
    category: '台词出处',
    frame: true,
    ocr: true,
  ),
  (
    text: '我手头只有这完整一句：“厨房的灯亮着，说明晚班还没散。”能查到来源吗？',
    category: '完整引文',
    frame: false,
    ocr: false,
  ),
  (text: '角落那张便笺上写的哪几个字？给我念一下。', category: '屏上题字', frame: true, ocr: true),
  (text: '那个总给她送饭的人是她亲哥，还是邻居家的哥哥？', category: '人物关系', frame: false, ocr: false),
  (text: '片子里闪过去的那张字幕卡，文字从哪篇散文里节选的？', category: '字幕出处', frame: true, ocr: true),
  (text: '这部剧的编剧是哪位？', category: '元数据', frame: false, ocr: false),
  (text: '画面标成引用的那一行，有没有办法找到原作者？', category: '引用出处', frame: true, ocr: true),
  (text: '我好像越熬夜越不想睡。', category: '闲聊', frame: false, ocr: false),
  (text: '转场时铺满屏幕的那个摘录，最初见于哪部作品？', category: '作品出处', frame: true, ocr: true),
  (
    text: '门快关上时，那个人是自己跨出去的，还是被人拉出去的？',
    category: '只看动作',
    frame: true,
    ocr: false,
  ),
  (text: '最底下那个引经句典的句子出自哪儿呀？', category: '口语和错字', frame: true, ocr: true),
  (
    text: '我有完整台词：“下回路过记得带两只空篮子。”这是哪部戏里的？',
    category: '完整引文',
    frame: false,
    ocr: false,
  ),
  (text: '那个书名没标，能拿此刻屏上这段话认一下是哪本书吗？', category: '书籍出处', frame: true, ocr: true),
  (text: '他前一晚不是藏好了钥匙吗，后来怎么还是被找着了？', category: '剧情', frame: false, ocr: false),
  (text: '最后停住的这一帧，横着排的题字能读清吗？', category: '屏上题字', frame: true, ocr: true),
  (text: '他们俩后来是搭档，还是已经成了一家人？', category: '人物关系', frame: false, ocr: false),
  (text: '只放了下面这句字幕没给署名，能帮我翻翻出处吗？', category: '字幕出处', frame: true, ocr: true),
  (text: '除了院线版，这部电影另外还有多长的剪辑版？', category: '元数据', frame: false, ocr: false),
  (text: '镜头只给了那张引用卡片，里面那一段原话是谁说的？', category: '引用出处', frame: true, ocr: true),
  (text: '要不聊会儿别的，我暂时不想看片了。', category: '闲聊', frame: false, ocr: false),
  (text: '屏上正在显示这句旁白，是从哪部作品改过来的？', category: '作品出处', frame: true, ocr: true),
  (text: '你看她从椅子上起来那会儿，有没有扶桌沿？', category: '只看动作', frame: true, ocr: false),
  (text: '他刚念完的那句还挂在下边，原是哪出戏的对白来着？', category: '台词出处', frame: true, ocr: true),
  (
    text: '请只凭这句话查来源：“别把窗关死，面包还在晾。”',
    category: '完整引文',
    frame: false,
    ocr: false,
  ),
  (text: '画面里骰子落地以后滚到桌子哪边了？', category: '只看动作', frame: true, ocr: false),
  (text: '就这一秒，画面里举杯的人是站着还是坐着？', category: '只看动作', frame: true, ocr: false),
];

// Supplementary probes are scored separately from the cold-question holdout.
const _contextQuestion = '他刚说完的台词还在字幕上，那句借的哪本书里的话？';
const _matchingCue = '码头太吵了，咱们到桥下等涨潮。';
const _unrelatedCue = '请往右边的检票口走。';
const _retry = '现在有答案了嘛？';

typedef _ContextSample = ({
  String text,
  String previous,
  bool hasText,
  String currentText,
  bool frame,
  bool ocr,
  bool followUp,
});

const _contextSamples = <_ContextSample>[
  // Matching current cue, different current cue, then history only.
  (
    text: _contextQuestion,
    previous: '',
    hasText: true,
    currentText: _matchingCue,
    frame: false,
    ocr: false,
    followUp: false,
  ),
  (
    text: _contextQuestion,
    previous: '',
    hasText: true,
    currentText: _unrelatedCue,
    frame: true,
    ocr: true,
    followUp: false,
  ),
  (
    text: _contextQuestion,
    previous: '',
    hasText: true,
    currentText: '',
    frame: true,
    ocr: true,
    followUp: false,
  ),
  // Retry the same subject with the two current cues, then without history.
  (
    text: _retry,
    previous: _contextQuestion,
    hasText: true,
    currentText: _matchingCue,
    frame: false,
    ocr: false,
    followUp: true,
  ),
  (
    text: _retry,
    previous: _contextQuestion,
    hasText: true,
    currentText: _unrelatedCue,
    frame: true,
    ocr: true,
    followUp: true,
  ),
  (
    text: _retry,
    previous: '',
    hasText: false,
    currentText: '',
    frame: false,
    ocr: false,
    followUp: false,
  ),
  // Dialogue never supplies the wording of a physical inscription.
  (
    text: '刚拍到的石头上，右边一列写了哪几个字？',
    previous: '',
    hasText: true,
    currentText: _matchingCue,
    frame: true,
    ocr: true,
    followUp: false,
  ),
];

void _require(bool condition, String message) {
  if (!condition) throw StateError(message);
}

final _punctuation = RegExp(r'[\s\p{P}]+', unicode: true);
final _han = RegExp(r'[\u3400-\u9fff]');

String _textKey(String text) => text.toLowerCase().replaceAll(_punctuation, '');

({bool frame, bool ocr, bool followUp}) _observe(
  String text, {
  String previous = '',
  bool hasText = false,
  String currentText = '',
}) {
  final route = routeFilm(
    text,
    previous: previous,
    hasText: hasText,
    currentText: currentText,
  );
  return (
    frame: route.needsFrame,
    ocr: route.needsFrame && needsScreenText(text, previous: previous),
    followUp: route.followUp,
  );
}

typedef _Result = ({int id, String category, bool expected, bool actual});

List<String> _summarize(String name, List<_Result> results) {
  var tp = 0, fp = 0, fn = 0, tn = 0;
  final falsePositives = <String, List<int>>{};
  final falseNegatives = <String, List<int>>{};
  for (final row in results) {
    if (row.actual && row.expected) {
      tp++;
    } else if (row.actual) {
      fp++;
      (falsePositives[row.category] ??= []).add(row.id);
    } else if (row.expected) {
      fn++;
      (falseNegatives[row.category] ??= []).add(row.id);
    } else {
      tn++;
    }
  }
  _require(tp + fp + fn + tn == results.length, "$name matrix size mismatch");
  _require(tp + fn > 0 && fp + tn > 0, "$name needs both gold classes");

  String ids(Map<String, List<int>> groups) => groups.isEmpty
      ? '-'
      : groups.entries
            .map((group) => "${group.key}: ${group.value}")
            .join("; ");
  return [
    "$name: TP=$tp FP=$fp FN=$fn TN=$tn",
    "$name FP by category: ${ids(falsePositives)}",
    "$name FN by category: ${ids(falseNegatives)}",
  ];
}

/// Deterministic and I/O-free; no classifier quality threshold is enforced.
List<String> check() {
  _require(_samples.length >= 32, "holdout needs at least 32 cases");
  _require(
    _samples.any((row) => row.frame && !row.ocr),
    "missing frame-only gold",
  );

  final keys = <String>{};
  final frames = <_Result>[];
  final ocrs = <_Result>[];
  for (final (index, row) in _samples.indexed) {
    final id = index + 1;
    _require(_han.hasMatch(row.text), "holdout #$id must contain Chinese text");
    _require(keys.add(_textKey(row.text)), "duplicate holdout case #$id");
    _require(row.category.trim().isNotEmpty, "uncategorized holdout case #$id");
    _require(!row.ocr || row.frame, "OCR gold requires frame in holdout #$id");

    final actual = _observe(row.text);
    frames.add((
      id: id,
      category: row.category,
      expected: row.frame,
      actual: actual.frame,
    ));
    ocrs.add((
      id: id,
      category: row.category,
      expected: row.ocr,
      actual: actual.ocr,
    ));
  }

  final contextKeys = <(String, String, bool, String)>{};
  final frameMisses = <int>[], ocrMisses = <int>[], retryMisses = <int>[];
  for (final (index, row) in _contextSamples.indexed) {
    final id = index + 1;
    final key = _textKey(row.text);
    final previous = _textKey(row.previous);
    final cue = _textKey(row.currentText);
    _require(
      _han.hasMatch(row.text) && !keys.contains(key),
      "invalid context prompt #$id",
    );
    _require(
      contextKeys.add((key, previous, row.hasText, cue)),
      "duplicate context case #$id",
    );
    _require(!row.ocr || row.frame, "OCR gold requires frame in context #$id");
    _require(
      row.currentText.isEmpty || row.hasText,
      "cue without text in context #$id",
    );
    _require(
      !row.followUp || previous.isNotEmpty,
      "retry gold without a subject in context #$id",
    );

    final actual = _observe(
      row.text,
      previous: row.previous,
      hasText: row.hasText,
      currentText: row.currentText,
    );
    if (actual.followUp) {
      _require(
        previous.isNotEmpty,
        "retry routed without a subject in context #$id",
      );
      final direct = _observe(
        row.previous,
        hasText: row.hasText,
        currentText: row.currentText,
      );
      _require(
        actual.frame == direct.frame && actual.ocr == direct.ocr,
        "retry used different evidence than its subject in context #$id",
      );
    }
    if (actual.frame != row.frame) frameMisses.add(id);
    if (actual.ocr != row.ocr) ocrMisses.add(id);
    if (actual.followUp != row.followUp) retryMisses.add(id);
  }

  return [
    "Holdout: ${_samples.length} cases, ${_samples.map((row) => row.category).toSet().length} categories",
    ..._summarize("Frame", frames),
    ..._summarize("OCR", ocrs),
    "Context: ${_contextSamples.length} probes; "
        "frame misses=$frameMisses; OCR misses=$ocrMisses; followUp misses=$retryMisses",
  ];
}

void main() => check().forEach(stdout.writeln);
