import 'protocol.dart';
import 'tmdb_identity.dart';
import 'tmdb_title.dart';

int _workYear(Vod vod) {
  final year = firstYear(vod.vodYear);
  return year > 0 ? year : firstYear(vod.vodName);
}

String _titleKey(String title) {
  final cleaned = removeYearFromTitle(title, firstYear(title));
  return normalizeTitle(cleaned.isEmpty ? title : cleaned);
}

int _workRank(Vod candidate, Vod saved, TmdbItem expected) {
  final declared =
      candidate.tmdb?.identity ??
      TmdbIdentity.from(
        candidate.extra['media_type'],
        candidate.extra['tmdb_id'],
      );
  if (declared != null) return declared == expected.identity ? 3 : 0;
  final title = _titleKey(candidate.vodName);
  if (title.isEmpty ||
      (title != _titleKey(expected.title) && title != _titleKey(saved.vodName))) {
    return 0;
  }
  final year = expected.year > 0 ? expected.year : _workYear(saved);
  final actualYear = _workYear(candidate);
  if (year == 0 || actualYear == 0) return 1;
  return year == actualYear ? 2 : 0;
}

bool historyShareMatchesWork(Vod response, Vod saved, TmdbItem expected) =>
    _workRank(response, saved, expected) > 0;

/// 只有从错误历史分享重新找到的目录需要逐条排除错片，不改变普通目录展开行为。
class RecoveredHistoryDirectory extends Vod {
  RecoveredHistoryDirectory(Vod directory, this.saved, this.expected)
    : super(
        vodId: directory.vodId,
        vodName: saved.vodName,
        vodTag: 'folder',
        verifiedHistoryIdentity: expected.identity,
        vodPic: directory.vodPic ?? saved.vodPic,
        vodYear: expected.year > 0 ? expected.year.toString() : saved.vodYear,
        extra: {
          'tmdb_id': expected.tmdbId,
          'media_type': expected.mediaType.wireName,
        },
      );

  final Vod saved;
  final TmdbItem expected;

  bool accepts(Vod item) => historyShareMatchesWork(item, saved, expected);
}

/// 重绑可播放条目比推荐近似片名更严格：只认原站唯一能确认的作品目录。
Vod? historyShareDirectory(
  Iterable<Vod> results,
  Vod saved,
  TmdbItem expected,
) {
  final best = <String, Vod>{};
  var bestRank = 0;
  for (final entry in results) {
    if (!isBridgeFolderVodId(entry.vodId)) continue;
    final rank = _workRank(entry, saved, expected);
    if (rank == 0 || rank < bestRank) continue;
    if (rank > bestRank) {
      best.clear();
      bestRank = rank;
    }
    best[entry.vodId] = entry;
  }
  return best.length == 1 ? best.values.single : null;
}
