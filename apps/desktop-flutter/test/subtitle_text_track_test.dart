import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/subtitle_text_track.dart';

void main() {
  test('SRT sorts visible text and assigns stable unique one-based ids', () {
    const source =
        '\ufeff8\r\n00:00:03,000 --> 00:00:04,000\r\n<i>Later &amp; final</i>\r\n\r\n8\r\n00:00:01,000 --> 00:00:02,000\r\nFirst\r\nline\r\n';
    final track = SubtitleTextTrack.parse(source, 'SRT');
    expect(track.document.cues.map((c) => c.index), [1, 2]);
    expect(track.document.cues.map((c) => c.startMs), [1000, 3000]);
    expect(track.document.cues.map((c) => c.text), [
      'First\nline',
      'Later & final',
    ]);
    expect(track.renderTranslated({}), source);
    final translated = track.renderTranslated({2: '最后', 99: 'ignored'});
    expect(translated, contains('<i>最后</i>'));
    expect(translated, contains('00:00:03,000 --> 00:00:04,000'));
    expect(translated, contains('First\r\nline'));
  });

  test('VTT preserves header, identifiers, settings and markup', () {
    const source =
        'WEBVTT fixture\nKind: captions\n\nNOTE metadata\nnot a cue\n\nlate\n00:03.000 --> 00:04.000 align:start\n<v Alice><c.warm>Late &lt;one&gt;</c></v>\n\nearly\n00:00:01.000 --> 00:00:02.500\n<b>Early</b>\n';
    final track = SubtitleTextTrack.parse(source, 'vtt');
    expect(track.document.cues.map((c) => c.text), ['Early', 'Late <one>']);
    final translated = track.renderTranslated({2: '<译文> & value'});
    expect(translated, contains('WEBVTT fixture\nKind: captions'));
    expect(translated, contains('NOTE metadata\nnot a cue'));
    expect(translated, contains('late\n00:03.000 --> 00:04.000 align:start'));
    expect(
      translated,
      contains('<v Alice><c.warm>&lt;译文&gt; &amp; value</c></v>'),
    );
    expect(translated, contains('<b>Early</b>'));
  });

  for (final format in ['ass', 'ssa']) {
    test('$format preserves styles, overrides, drawings and source escapes', () {
      const source =
          '[Script Info]\r\nTitle: fixture\r\n[V4+ Styles]\r\nStyle: Default,Arial,20\r\n[Events]\r\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\r\nComment: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,keep comment\r\nDialogue: 0,0:00:01.00,0:00:05.00,Default,,0,0,0,,{\\i1}Hello{\\i0}\\NWorld{\\p1}m 0 0 l 20 20{\\p0}\r\nDialogue: 0,0:00:02.00,0:00:03.00,Default,,0,0,0,,{\\p1}m 0 0 l 10 10\r\n';
      final track = SubtitleTextTrack.parse(source, format);
      expect(track.document.cues, hasLength(1));
      expect(track.document.cues.single.text, 'Hello\nWorld');
      final translated = track.renderTranslated({1: '你好\n世界'});
      expect(translated, contains(r'{\i1}你好{\i0}\N世界{\p1}m 0 0 l 20 20{\p0}'));
      expect(translated, contains(r'{\p1}m 0 0 l 10 10'));
      expect(translated, contains('Style: Default,Arial,20\r\n'));
      expect(translated, contains('0:00:01.00,0:00:05.00,Default,,0,0,0,,'));
      final safe = track.renderTranslated({1: '{\\p1} injected\n\nnew line'});
      expect(safe, isNot(contains(r'{\p1} injected')));
      expect(safe, isNot(contains('injected\n')));
    });
  }

  test('text replacement cannot create extra subtitle blocks or tags', () {
    final track = SubtitleTextTrack.parse(
      '1\n00:00:01,000 --> 00:00:02,000\n<i>one</i>\n',
      'srt',
    );
    final result = track.renderTranslated({1: 'a\n\n<b>b</b>'});
    expect(result, contains('<i>a\n&lt;b&gt;b&lt;/b&gt;</i>'));
    expect(SubtitleTextTrack.parse(result, 'srt').document.cues, hasLength(1));
    expect(track.renderTranslated({1: '  '}), track.renderTranslated({}));
  });

  test('consecutive whitespace-only blank lines collapse safely in SRT/VTT/ASS roundtrip', () {
    final cases = [
      'first\n \n \nsecond',
      'first\n\t\n \t \n  \nsecond',
      'first\r\n \r\n\t\r\nsecond',
      'first\n\u3000\n\u00a0\nsecond',
      '\n \nfirst  keep\n \n \n  second\n\t\n',
    ];
    final expected = [
      'first\nsecond',
      'first\nsecond',
      'first\nsecond',
      'first\nsecond',
      'first  keep\n  second',
    ];

    const plainSrtSource =
        '1\n00:00:01,000 --> 00:00:02,000\none\n\n2\n00:00:03,000 --> 00:00:04,000\ntwo\n';
    final plainSrtTrack = SubtitleTextTrack.parse(plainSrtSource, 'srt');
    for (var i = 0; i < cases.length; i++) {
      final rendered = plainSrtTrack.renderTranslated({1: cases[i]});
      final reparsed = SubtitleTextTrack.parse(rendered, 'srt');
      expect(reparsed.document.cues, hasLength(2));
      expect(reparsed.document.cues[0].text, expected[i]);
      expect(reparsed.document.cues[1].text, 'two');
    }

    const srtSource =
        '1\n00:00:01,000 --> 00:00:02,000\n<i>one</i>\n\n2\n00:00:03,000 --> 00:00:04,000\ntwo\n';
    final srtTrack = SubtitleTextTrack.parse(srtSource, 'srt');
    for (var i = 0; i < cases.length; i++) {
      final rendered = srtTrack.renderTranslated({1: cases[i]});
      expect(rendered, contains('00:00:01,000 --> 00:00:02,000'));
      expect(rendered, contains('<i>${expected[i]}</i>'));
      final reparsed = SubtitleTextTrack.parse(rendered, 'srt');
      expect(reparsed.document.cues, hasLength(2));
      expect(reparsed.document.cues[0].text, expected[i]);
      expect(reparsed.document.cues[1].text, 'two');
    }

    const plainVttSource =
        'WEBVTT\n\n00:01.000 --> 00:02.000\none\n\n00:03.000 --> 00:04.000\ntwo\n';
    final plainVttTrack = SubtitleTextTrack.parse(plainVttSource, 'vtt');
    for (var i = 0; i < cases.length; i++) {
      final rendered = plainVttTrack.renderTranslated({1: cases[i]});
      final reparsed = SubtitleTextTrack.parse(rendered, 'vtt');
      expect(reparsed.document.cues, hasLength(2));
      expect(reparsed.document.cues[0].text, expected[i]);
      expect(reparsed.document.cues[1].text, 'two');
    }

    const vttSource =
        'WEBVTT\n\ncue-1\n00:01.000 --> 00:02.000 align:start\n<v Alice><c.warm>one</c></v>\n\ncue-2\n00:03.000 --> 00:04.000\ntwo\n';
    final vttTrack = SubtitleTextTrack.parse(vttSource, 'vtt');
    for (var i = 0; i < cases.length; i++) {
      final rendered = vttTrack.renderTranslated({1: cases[i]});
      expect(rendered, contains('cue-1\n00:01.000 --> 00:02.000 align:start'));
      expect(rendered, contains('<v Alice><c.warm>${expected[i]}</c></v>'));
      final reparsed = SubtitleTextTrack.parse(rendered, 'vtt');
      expect(reparsed.document.cues, hasLength(2));
      expect(reparsed.document.cues[0].text, expected[i]);
      expect(reparsed.document.cues[1].text, 'two');
    }

    const assSource =
        '[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\\i1}one{\\i0}\n';
    final assTrack = SubtitleTextTrack.parse(assSource, 'ass');
    final assRendered = assTrack.renderTranslated({1: 'first\n \n\t\nsecond'});
    expect(assRendered, contains(r'{\i1}first\Nsecond{\i0}'));
    final assReparsed = SubtitleTextTrack.parse(assRendered, 'ass');
    expect(assReparsed.document.cues, hasLength(1));
    expect(assReparsed.document.cues.single.text, 'first\nsecond');
  });

  test(
    'source linebreaks cannot combine with translated breaks into extra cues',
    () {
      final track = SubtitleTextTrack.parse(
        '1\n00:00:01,000 --> 00:00:02,000\nfirst\nsecond\n',
        'srt',
      );
      final result = track.renderTranslated({1: 'a\nb\nc'});
      expect(
        SubtitleTextTrack.parse(result, 'srt').document.cues,
        hasLength(1),
      );
      expect(result, isNot(contains('a\nb\n\nc')));
      expect(
        SubtitleTextTrack.parse(
          result,
          'srt',
        ).document.cues.single.text.replaceAll(RegExp(r'\s+'), ''),
        'abc',
      );
    },
  );

  test(
    'literal braces are readable text while source overrides stay hidden',
    () {
      final track = SubtitleTextTrack.parse(
        r'1'
            '\n00:00:01,000 --> 00:00:02,000\n'
            r'{\an8}{a} &quot;text&quot;'
            '\n',
        'srt',
      );
      expect(track.document.cues.single.text, '{a} "text"');
    },
  );

  test('rejects unsupported, malformed, empty and over-limit sources', () {
    for (final format in ['sub', 'ttml', '']) {
      expect(
        () => SubtitleTextTrack.parse('text', format),
        throwsFormatException,
      );
    }
    for (final source in [
      '',
      'garbage',
      '1\n00:99:01,000 --> 00:99:02,000\ntext',
      '1\n00:00:02,000 --> 00:00:01,000\ntext',
      '1\n00:00:01,000 --> 00:00:02,000\ntext\n\nbad block',
      '1\n00:00:01,000 --> 00:00:02,000\n\u0000',
    ]) {
      expect(
        () => SubtitleTextTrack.parse(source, 'srt'),
        throwsFormatException,
      );
    }
    expect(
      () => SubtitleTextTrack.parse('x' * (4 * 1024 * 1024 + 1), 'srt'),
      throwsFormatException,
    );
    expect(
      () => SubtitleTextTrack.parse('中' * (2 * 1024 * 1024), 'srt'),
      throwsFormatException,
    );
    expect(
      () => SubtitleTextTrack.parse('\n' * 100000, 'srt'),
      throwsFormatException,
    );
    const cue = '1\n00:00:01,000 --> 00:00:02,000\nx\n\n';
    expect(
      () => SubtitleTextTrack.parse(cue * 20001, 'srt'),
      throwsFormatException,
    );
    expect(
      () => SubtitleTextTrack.parse('WEBVTT\n\n00:01.000 --> wrong\nx', 'vtt'),
      throwsFormatException,
    );
    expect(
      () => SubtitleTextTrack.parse(
        '[Events]\nFormat: Start, End, Text\nDialogue: wrong,0:00:02.00,x',
        'ass',
      ),
      throwsFormatException,
    );
  });
}
