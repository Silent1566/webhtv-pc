import 'package:flutter/material.dart';

import '../core/navigation_playback_target.dart';
import '../core/tmdb_title.dart';
import '../services/navigation_playback_session.dart';

class NavigationPlaybackCandidates extends StatelessWidget {
  const NavigationPlaybackCandidates({
    super.key,
    required this.session,
    required this.onSelected,
    this.currentSiteKey,
  });
  final NavigationPlaybackSession session;
  final ValueChanged<NavigationPlaybackMatch> onSelected;
  final String? currentSiteKey;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final matches = session.matches
          .where((match) => match.site.key != currentSiteKey)
          .toList();
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              '其他来源 · ${session.completedCount}/${session.sources.length} 已完成',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          if (matches.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('暂未匹配到其他来源'),
            ),
          for (final match in matches)
            ListTile(
              key: ValueKey('navigation-candidate-${match.key}'),
              leading: const Icon(Icons.swap_horiz),
              title: Text(match.site.name),
              subtitle: Text(navigationCandidateDescription(match)),
              onTap: () => onSelected(match),
            ),
          if (!session.matchingComplete && !session.cancelled)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: session.cancel,
                child: const Text('停止后台搜索'),
              ),
            ),
        ],
      );
    },
  );
}

String navigationCandidateDescription(NavigationPlaybackMatch match) {
  final metadataSeason = match.episode.extra['tmdb_season_number'];
  final namedSeason = sourceSeasonNumber(match.episode.name);
  final lineSeason = sourceSeasonNumber(match.line.flag);
  final season =
      match.seasonNumber ??
      (metadataSeason is int && metadataSeason >= 0
          ? metadataSeason
          : namedSeason >= 0
          ? namedSeason
          : lineSeason >= 0
          ? lineSeason
          : null);
  final number = match.episodeNumber ?? sourceEpisodeNumber(match.episode.name);
  final label = season == null
      ? match.episode.name
      : '第 $season 季${number > 0 ? ' 第 $number 集' : ''} · ${match.episode.name}';
  final reason = match.confidence == 'tmdb' ? 'TMDB 身份一致' : '片名与年份一致';
  return '$label · $reason · 已匹配，播放待验证';
}
