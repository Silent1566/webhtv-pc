import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/external_detail_meta.dart';
import 'package:webhtv_pc/core/external_meta.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/core/person_work_filters.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/core/tmdb_match_policy.dart';

MetaCandidate candidate(
  int id,
  String title, {
  String original = '',
  int year = 2024,
  int episodeCount = 0,
  bool? isAnimation,
  MetaSourceKind kind = MetaSourceKind.douban,
}) => MetaCandidate(
  identity: MetaIdentity.of(kind, TmdbMediaType.tv, id)!,
  title: title,
  originalTitle: original,
  year: year,
  episodeCount: episodeCount,
  isAnimation: isAnimation,
);

void main() {
  test('missing external fields use source data while title follows configured default priority', () {
    final value = ExternalDetailMeta.douban(
      identity: MetaIdentity.of(MetaSourceKind.douban, TmdbMediaType.tv, 1)!,
      subject: {'title': '外部标题'},
    )!;
    final merged = value.forSource(
      Vod(
        vodId: 'video',
        vodName: '来源标题',
        vodContent: '来源简介',
        vodPic: 'https://img.example/source.jpg',
        vodActor: '来源演员',
        vodDirector: '来源导演',
        vodYear: '2024',
        vodArea: '中国大陆',
        extra: {'vod_lang': '汉语普通话', 'type_name': '剧情'},
      ),
    );
    expect(merged.title, '外部标题');
    expect(merged.overview, '来源简介');
    expect(merged.posterUrl, 'https://img.example/source.jpg');
    expect(merged.cast.single.name, '来源演员');
    expect(merged.directors, ['来源导演']);
    expect(merged.languages, ['汉语普通话']);
  });
  test('确定性跨源映射凭据：IMDb 编号从两家各自的载荷里取到', () {
    final bangumi = ExternalDetailMeta.bangumi(
      identity: MetaIdentity.of(
        MetaSourceKind.bangumi,
        TmdbMediaType.tv,
        187187,
      )!,
      subject: {
        'name_cn': '怪奇物语',
        'infobox': [
          {'key': 'imdb_id', 'value': 'tt4574334'},
          {'key': '导演', 'value': 'Shawn Levy'},
        ],
      },
    )!;
    expect(bangumi.imdbId, 'tt4574334');

    final douban = ExternalDetailMeta.douban(
      identity: MetaIdentity.of(MetaSourceKind.douban, TmdbMediaType.tv, 1)!,
      subject: {'title': '怪奇物语', 'imdb': 'tt4574334'},
    )!;
    expect(douban.imdbId, 'tt4574334');

    // 形状不对就不认：不能把随便一串字符当 IMDb 编号去做确定性映射。
    final bogus = ExternalDetailMeta.bangumi(
      identity: MetaIdentity.of(MetaSourceKind.bangumi, TmdbMediaType.tv, 2)!,
      subject: {
        'name_cn': '无编号',
        'infobox': [
          {'key': 'imdb_id', 'value': 'n/a'},
        ],
      },
    )!;
    expect(bogus.imdbId, isEmpty);
  });

  test(
    'another season is rejected even when original title and year match',
    () {
      expect(
        MetaMatchRules.choose(
          [candidate(1, '怪奇物语 第一季', original: 'Stranger Things')],
          query: const MetaQuery(
            title: '怪奇物语 第二季',
            aliases: ['Stranger Things'],
            year: 2024,
          ),
        ),
        isNull,
      );
    },
  );
  test('the same identity appearing twice is not an ambiguous match', () {
    expect(
      MetaMatchRules.choose([
        candidate(1, '繁花'),
        candidate(1, '繁花'),
      ], query: const MetaQuery(title: '繁花', year: 2024))?.identity.id,
      1,
    );
  });
  test(
    'search strips quality noise rather than sending a release filename',
    () {
      expect(const MetaQuery(title: '繁花 1080p').queries.first, '繁花');
    },
  );
  test(
    'a director is not cast just because their occupations include actor',
    () {
      final value = ExternalDetailMeta.douban(
        identity: MetaIdentity.of(
          MetaSourceKind.douban,
          TmdbMediaType.tv,
          26359270,
        )!,
        subject: {
          'title': '怪奇物语',
          'intro': '介绍',
          'rating': {'value': 9.1},
          'pubdate': ['2016-07-15(美国)'],
          'durations': ['50分钟'],
          'cover': {'url': 'https://img.example/poster.jpg'},
        },
        credits: [
          {
            'id': '1289935',
            'name': '肖恩·利维',
            'character': '导演 Director',
            'roles': ['导演', '制片人', '演员', '编剧'],
            'avatar': {'large': 'https://img.example/director.jpg'},
          },
          {
            'id': '1051526',
            'name': '范伟',
            'character': '演员 Actor (饰 王响)',
            'roles': ['演员', '配音'],
            'avatar': {'large': 'https://img.example/actor.jpg'},
          },
        ],
      )!;
      expect(value.data.cast.map((p) => p.name), ['范伟']);
      expect(value.data.crew.single.name, '肖恩·利维');
      expect(value.data.cast.single.subtitle, '王响');
      expect(value.data.crew.single.subtitle, '导演');
      expect(value.data.releaseDate, '2016-07-15');
      expect(value.data.ratingLabel, '豆瓣 9.1');
    },
  );
  test('nested movie covers and filmography posters remain visible', () {
    final value = ExternalDetailMeta.douban(
      identity: MetaIdentity.of(MetaSourceKind.douban, TmdbMediaType.movie, 1)!,
      subject: {
        'title': '电影',
        'cover': {
          'large': {'url': 'https://img.example/movie.jpg'},
        },
      },
    )!;
    expect(value.data.posterUrl, 'https://img.example/movie.jpg');
    final person = ExternalPersonMeta.douban(
      ref: const MetaPersonRef(kind: MetaSourceKind.douban, id: 1051526),
      celebrity: {
        'title': '范伟',
        'cover': {
          'large': {'url': 'https://img.example/person.jpg'},
        },
        'extra': {
          'info': [
            ['性别', '男'],
            ['出生日期', '1962年9月2日'],
            ['出生地', '中国,辽宁,沈阳'],
          ],
        },
      },
      works: [
        {
          'roles': ['演员 (饰 王响)'],
          'work': {
            'id': '35588177',
            'title': '漫长的季节',
            'type': 'tv',
            'year': '2023',
            'rating': {'value': 9.4},
            'pic': {'normal': 'https://img.example/work.jpg'},
          },
        },
        {
          'roles': ['演员'],
          'work': {
            'id': '2997297',
            'title': '马大帅',
            'type': 'tv',
            'year': '2004',
          },
        },
      ],
    )!;
    expect(person.department, contains('1962年9月2日'));
    expect(
      person.castWorks.first.item.posterUrl,
      'https://img.example/work.jpg',
    );
    expect(person.castWorks.first.character, '王响');
    expect(person.castWorks.first.item.externalIdentityKey, 'douban:tv:35588177');
    expect(person.castWorks.every((w) => w.item.identity == null), isTrue);
    expect(
      PersonWorkFilters.from(person.castWorks, person.crewWorks).all.length,
      2,
    );
  });
  test('Bangumi 同名人物作品保留各自的 subject ID，不伪造 TMDB 身份', () {
    final person = ExternalPersonMeta.bangumi(
      ref: const MetaPersonRef(kind: MetaSourceKind.bangumi, id: 23),
      person: {'name': '制作人'},
      subjects: [
        {'id': 431299, 'name_cn': '作品'},
        {'id': 431300, 'name_cn': '作品'},
        {'id': -1, 'name_cn': '无效作品'},
      ],
    )!;
    final works = PersonWorkFilters.from([], person.crewWorks).all;
    expect(works.map((w) => w.item.externalIdentityKey),
        unorderedEquals(['bangumi:tv:431299', 'bangumi:tv:431300', null]));
    expect(works.every((w) => w.item.identity == null), isTrue);
  });

  test('unknown Bangumi eps does not hide total episodes or infobox cast', () {
    final value = ExternalDetailMeta.bangumi(
      identity: MetaIdentity.of(
        MetaSourceKind.bangumi,
        TmdbMediaType.tv,
        431299,
      )!,
      subject: {
        'name_cn': '漫长的季节',
        'name': 'The Long Season',
        'eps': 0,
        'total_episodes': 12,
        'infobox': [
          {'key': '主演', 'value': '范伟 / 秦昊'},
          {'key': '导演', 'value': '辛爽'},
          {'key': '每集长', 'value': '50分钟'},
        ],
      },
    )!;
    expect(value.data.episodeCount, 12);
    expect(value.data.cast.map((p) => p.name), ['范伟', '秦昊']);
  });

  group('外部源同名真人剧与动漫消歧', () {
    test('显式动漫/真人分类按 isAnimation 区分同名候选并拒绝不兼容候选', () {
      final candidates = [
        candidate(
          243224,
          '凡人修仙传',
          year: 2025,
          episodeCount: 30,
          isAnimation: false,
          kind: MetaSourceKind.bangumi,
        ),
        candidate(
          106449,
          '凡人修仙传',
          year: 2020,
          episodeCount: 204,
          isAnimation: true,
          kind: MetaSourceKind.bangumi,
        ),
      ];
      final animePick = MetaMatchRules.choose(
        candidates,
        query: const MetaQuery(
          title: '凡人修仙传',
          isTv: true,
          sourceKind: SourceKind.animation,
        ),
      );
      expect(animePick?.identity.id, 106449);

      final livePick = MetaMatchRules.choose(
        candidates,
        query: const MetaQuery(
          title: '凡人修仙传',
          isTv: true,
          sourceKind: SourceKind.liveAction,
        ),
      );
      expect(livePick?.identity.id, 243224);

      // 只有真人候选时，动漫源必须拒绝而不硬凑
      expect(
        MetaMatchRules.choose(
          [candidates.first],
          query: const MetaQuery(
            title: '凡人修仙传',
            isTv: true,
            sourceKind: SourceKind.animation,
          ),
        ),
        isNull,
      );
    });

    test('无分类且带更新年 2025 时通过 204 集证据排除 30 集真人剧并命中 2020 长篇动漫', () {
      final candidates = [
        candidate(
          243224,
          '凡人修仙传',
          year: 2025,
          episodeCount: 30,
          isAnimation: false,
          kind: MetaSourceKind.bangumi,
        ),
        candidate(
          106449,
          '凡人修仙传',
          year: 2020,
          episodeCount: 204,
          isAnimation: true,
          kind: MetaSourceKind.bangumi,
        ),
      ];
      const evidence = SourceEpisodeEvidence(
        observedCount: 204,
        maxEpisodeNumber: 204,
        capacityRequired: 204,
        ongoing: true,
      );
      final picked = MetaMatchRules.choose(
        candidates,
        query: const MetaQuery(
          title: '凡人修仙传',
          year: 2025,
          isTv: true,
          episodeCount: 204,
          episodeEvidence: evidence,
        ),
      );
      expect(picked?.identity.id, 106449);
    });

    test('无分类且集数相近的同名动漫与真人剧判歧义返回 null', () {
      final candidates = [
        candidate(
          1,
          '同名作品',
          year: 2025,
          episodeCount: 24,
          isAnimation: false,
          kind: MetaSourceKind.bangumi,
        ),
        candidate(
          2,
          '同名作品',
          year: 2024,
          episodeCount: 26,
          isAnimation: true,
          kind: MetaSourceKind.bangumi,
        ),
      ];
      const evidence = SourceEpisodeEvidence(
        observedCount: 25,
        maxEpisodeNumber: 25,
        capacityRequired: 25,
      );
      expect(
        MetaMatchRules.choose(
          candidates,
          query: const MetaQuery(
            title: '同名作品',
            isTv: true,
            episodeCount: 25,
            episodeEvidence: evidence,
          ),
        ),
        isNull,
      );
    });
  });

  group('外部源年份拆分重试与有效年份', () {
    test('爱我2025 / 带括号年份可拆出片名与年份，脏年份冲突时回退标题年份', () {
      final plain = const MetaQuery(title: '爱我2025', isTv: true).splitYear();
      expect(plain?.title, '爱我');
      expect(plain?.year, 2025);
      expect(plain?.effectiveYear, 2025);
      expect(const MetaQuery(title: '爱我2025').effectiveYear, 2025);

      final bracket = const MetaQuery(title: '爱我 (2025)').splitYear();
      expect(bracket?.title, '爱我');
      expect(bracket?.year, 2025);

      final dirtyYear = const MetaQuery(title: '爱我2025', year: 2026).splitYear();
      expect(dirtyYear?.title, '爱我');
      expect(dirtyYear?.year, 2025);
    });

    test('纯年份片名与无年份标题不拆分，且不把纯年份片名误当作上映年份', () {
      for (final title in ['1917', '2012', '2046', '漫长的季节']) {
        final query = MetaQuery(title: title);
        expect(query.splitYear(), isNull, reason: title);
        expect(query.effectiveYear, 0, reason: title);
      }
      expect(const MetaQuery(title: '漫长的季节', year: 2023).splitYear(), isNull);
      // 2046 于 2004 年上映：effectiveYear 为 0 时不会触发 >=3 年扣分。
      final picked = MetaMatchRules.choose(
        [candidate(1, '2046', year: 2004)],
        query: const MetaQuery(title: '2046'),
      );
      expect(picked?.identity.id, 1);
    });

    test('拆分后的查询保留原季号约束并能按拆出年份在同名候选中消歧', () {
      final split = const MetaQuery(title: '怪奇物语 第二季 2024', isTv: true).splitYear();
      expect(split?.title, '怪奇物语');
      expect(split?.year, 2024);
      expect(
        MetaMatchRules.choose(
          [candidate(1, '怪奇物语 第一季', year: 2024)],
          query: split!,
        ),
        isNull,
      );

      final loveSplit = const MetaQuery(title: '爱我2025', isTv: true).splitYear()!;
      final picked = MetaMatchRules.choose(
        [
          candidate(10, '爱我', year: 2010),
          candidate(25, '爱我', year: 2025),
        ],
        query: loveSplit,
      );
      expect(picked?.identity.id, 25);
    });
  });
}
