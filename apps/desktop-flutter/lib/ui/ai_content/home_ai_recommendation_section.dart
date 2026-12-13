import 'package:flutter/material.dart';

import '../../core/ai_content/recommendation.dart';
import '../../core/tmdb_identity.dart';
import '../../state/app_state.dart';
import 'ai_recommendation_section.dart';

class HomeAiRecommendationSection extends StatelessWidget {
  const HomeAiRecommendationSection({
    super.key,
    required this.state,
    this.onOpenItem,
    this.onSearchTitle,
  });

  final AppState state;
  final ValueChanged<TmdbItem>? onOpenItem;
  final ValueChanged<String>? onSearchTitle;

  String _inputFingerprint() {
    final config = state.aiConfig.sanitized();
    return RecommendationCachePolicy.inputFingerprintOf(
      providerSignature: [
        config.protocol,
        config.endpoint,
        config.model,
        config.customUserAgent,
        config.recommendPrompt,
      ].join('|'),
      request: RecommendationRequest(
        source: RecommendationSource.history,
        siteKey: state.selectedSite?.key ?? '',
        contexts: [
          for (final row in state.recentHistory(limit: 24))
            WatchContextItem(
              title: row.vodName,
              mediaType: row.mediaType == 'movie'
                  ? RecommendationMediaType.movie
                  : RecommendationMediaType.tv,
              year: int.tryParse(row.vodYear),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) {
      if (!state.aiReady) return const SizedBox.shrink();
      return AiRecommendationSection(
        key: ValueKey((state, _inputFingerprint())),
        state: state,
        layout: AiRecommendationLayout.home,
        seedTitle: '',
        onOpenItem: onOpenItem,
        onSearchTitle: onSearchTitle,
        onCardsChanged: state.homeHeroSession.updateAiRecommendations,
      );
    },
  );
}
