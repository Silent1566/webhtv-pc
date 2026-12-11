import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/history_share_detail.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';

void main() {
  const expected = TmdbItem(
    tmdbId: 210596,
    mediaType: TmdbMediaType.tv,
    title: '重紫',
    subtitle: '2023',
  );
  final saved = Vod(vodId: 'https://www.alipan.com/s/fixture', vodName: '重紫');
  Vod entry(String id, String title, [String? year, int? tmdbId]) => Vod(
    vodId: id,
    vodName: title,
    vodYear: year,
    extra: {if (tmdbId != null) 'media_type': 'tv', 'tmdb_id': ?tmdbId},
  );

  test('another source ID alone is not a mismatch, but another series is', () {
    expect(
      historyShareMatchesWork(entry('new', '重紫（2023）'), saved, expected),
      isTrue,
    );
    expect(
      historyShareMatchesWork(entry('new', '九重紫', '2024'), saved, expected),
      isFalse,
    );
    expect(
      historyShareMatchesWork(
        entry('new', '重紫', null, 249972),
        saved,
        expected,
      ),
      isFalse,
    );
    expect(
      historyShareMatchesWork(
        entry('new', '原文别名', null, 210596),
        saved,
        expected,
      ),
      isTrue,
    );
  });

  test(
    'use the unique supported work directory, not the first substring hit',
    () {
      final wanted = entry('atvp_detail:76436', '重紫');
      final other = entry('atvp_detail:90593', '九重紫', '2024');
      expect(
        historyShareDirectory([other, wanted], saved, expected),
        same(wanted),
      );
      expect(historyShareDirectory([other], saved, expected), isNull);
      expect(
        historyShareDirectory(
          [wanted, entry('atvp_detail:2', '重紫')],
          saved,
          expected,
        ),
        isNull,
      );
      final dated = entry('atvp_detail:3', '重紫', '2023');
      expect(
        historyShareDirectory([wanted, dated], saved, expected),
        same(dated),
      );
      expect(
        historyShareDirectory(
          [entry('folder', '重紫'), entry(saved.vodId, '重紫')],
          saved,
          expected,
        ),
        isNull,
      );
    },
  );
}
