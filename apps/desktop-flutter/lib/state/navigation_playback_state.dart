part of 'app_state.dart';

class NavigationPlaybackSourceOption {
  const NavigationPlaybackSourceOption({
    required this.site,
    this.disabledReason,
  });
  final Site site;
  final String? disabledReason;
  bool get enabled => disabledReason == null;
}

class NavigationPlaybackSearchSnapshot {
  NavigationPlaybackSearchSnapshot._(
    this.keyword,
    this._service,
    Map<String, SiteResult> results,
    Set<String> quickSiteKeys,
  ) : results = Map.unmodifiable(results),
      quickSiteKeys = Set.unmodifiable(quickSiteKeys);

  final String keyword;
  final SiteService? _service;
  final Map<String, SiteResult> results;
  final Set<String> quickSiteKeys;
}

String playbackSourceKeyword(Vod vod, TmdbState? metadata) {
  final title = metadata?.detailData?.title.trim();
  return title != null && title.isNotEmpty ? title : vod.vodName.trim();
}

extension NavigationPlaybackState on AppState {
  NavigationPlaybackSettings get navigationPlaybackSettings =>
      _uiPreferences?.navigationPlayback ?? NavigationPlaybackSettings();

  String get navigationPlaybackScopeKey =>
      _activeRecord == null ? '' : 'config:${_activeRecord!.id}';

  NavigationSourceSelection get navigationPlaybackSelection =>
      navigationPlaybackSettings.forConfig(navigationPlaybackScopeKey);

  Future<bool> setNavigationPlaybackSettings(
    NavigationPlaybackSettings settings,
  ) async {
    final store = _uiPreferences;
    if (store == null) return false;
    final ok = await store.rememberNavigationPlayback(settings);
    if (ok) _notifyIfAlive();
    return ok;
  }

  List<NavigationPlaybackSourceOption> get navigationPlaybackSources {
    final config = effectiveConfig;
    if (config == null) return const [];
    final availability = {
      for (final item in siteItems) item.site.key: item.availability,
    };
    final byKey = {for (final site in config.sites) site.key: site};
    return [
      for (final key in navigationPlaybackSelection.orderKeys(byKey.keys))
        NavigationPlaybackSourceOption(
          site: byKey[key]!,
          disabledReason: _navigationSourceReason(
            byKey[key]!,
            availability[key],
          ),
        ),
    ];
  }

  String? _navigationSourceReason(Site site, SiteAvailability? availability) {
    if (site.indexs == 1) return '导航源不提供播放线路';
    if (site.hide || isSiteBlocked(site.key)) return '来源已隐藏或屏蔽';
    if (!site.searchable) return '来源不支持搜索';
    if (!site.changeable) return '来源不允许自动换源';
    if (availability == null ||
        (!availability.available && !availability.preparing)) {
      return availability?.reason ?? '来源运行时不可用';
    }
    return null;
  }

  NavigationPlaybackTarget navigationPlaybackTargetFor(
    Vod vod, {
    Site? origin,
    TmdbState? metadata,
  }) {
    final siteKey = origin?.key ?? '';
    final source = activeSourceKey;
    final database = _database;
    final cached = database == null || siteKey.isEmpty
        ? null
        : DatabaseTmdbMatchStore(
            database: database,
            configId: tmdbConfigId,
          ).find(siteKey: siteKey, vodId: vod.vodId, sourceTitle: vod.vodName);
    final identity =
        vod.tmdb?.identity ??
        TmdbIdentity.from(vod.extra['media_type'], vod.extra['tmdb_id']) ??
        metadata?.identity ??
        cached?.identity;
    final namedSeason = sourceSeasonNumber(vod.vodName);
    final rawSeason = asMap(vod.extra['tmdb'])['season_number'];
    final declaredSeason = asInt(vod.extra['tmdb_season_number']);
    final seasons = <int>{
      if (namedSeason >= 0) namedSeason,
      if (declaredSeason != null && declaredSeason >= 0) declaredSeason,
      if (vod.tmdb?.mediaType == TmdbMediaType.tv &&
          rawSeason is int &&
          rawSeason >= 0)
        rawSeason,
    };
    final season = seasons.length == 1 ? seasons.single : null;
    final base = NavigationPlaybackTarget(
      vod: vod,
      identity: identity,
      seasonNumber: season,
    );
    ResumeSeed? seed;
    int? resumeSeason;
    TmdbIdentity? historyIdentity;
    final exact = siteKey.isEmpty || vod.vodId.isEmpty
        ? null
        : findHistory(siteKey: siteKey, vodId: vod.vodId, sourceKey: source);
    final rows = <PlaybackHistory>[
      ?exact,
      ...findHistoryCandidatesAcrossSites(
        siteKey: siteKey,
        vodId: vod.vodId,
        vodName: vod.vodName,
        tmdbId: identity?.tmdbId ?? 0,
        mediaType: identity?.mediaType.wireName ?? '',
        sourceKey: source,
      ),
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    for (final row in rows) {
      if (row.sourceKey != source ||
          row.completed ||
          isExtraEpisodeName(row.episodeName)) {
        continue;
      }
      final type = TmdbMediaType.parse(row.mediaType);
      final recordIdentity = TmdbIdentity.of(type, row.tmdbId);
      final confidence = navigationTitleConfidence(
        base,
        Vod(
          vodId: row.vodId,
          vodName: row.vodName,
          vodYear: row.vodYear,
          extra: {'tmdb_id': row.tmdbId, 'media_type': row.mediaType},
        ),
      );
      if (confidence == MatchConfidence.rejected ||
          !identical(row, exact) && !MatchConfidence.canAutoPlay(confidence)) {
        continue;
      }
      final rowSeasons = navigationSeasonSignals([
        row.episodeName,
        row.flag,
        row.vodName,
      ]);
      if ((identity?.mediaType ?? type) != TmdbMediaType.movie &&
          (seasons.length > 1 ||
              rowSeasons.length != 1 ||
              season != null && rowSeasons.single != season ||
              sourceEpisodeNumber(row.episodeName) < 1)) {
        continue;
      }
      final start = ResumePositionPolicy.migrate(
        sourcePositionMs: row.positionMs,
        sourceDurationMs: row.durationMs,
        targetDurationMs: 0,
        sameEpisode: true,
      );
      if (start == null) continue;
      seed = ResumeSeed(
        flag: row.flag,
        episodeId: row.episodeId,
        episodeName: row.episodeName,
        positionMs: row.positionMs,
        durationMs: row.durationMs,
      );
      resumeSeason = rowSeasons.length == 1 ? rowSeasons.single : null;
      historyIdentity = recordIdentity;
      break;
    }
    final resolved = identity ?? historyIdentity;
    final type =
        resolved?.mediaType ?? TmdbMediaType.parse(vod.extra['media_type']);
    return NavigationPlaybackTarget(
      vod: vod,
      searchTitle: playbackSourceKeyword(vod, metadata),
      identity: resolved,
      seasonNumber: season,
      episodeNumber:
          seed == null && (type == TmdbMediaType.tv || season != null)
          ? 1
          : null,
      resumeSeed: seed,
      resumeSeasonNumber: resumeSeason,
      isMovie: type == TmdbMediaType.movie,
      expectedEpisodeCounts: navigationEpisodeCounts(metadata),
      knownRegularSeasonNumbers: navigationKnownRegularSeasonNumbers(metadata),
    );
  }

  Set<int> navigationKnownRegularSeasonNumbers(TmdbState? metadata) {
    if (metadata?.identity?.isTv != true) return const {};
    return navigationKnownRegularSeasons(metadata!.detail?['seasons']);
  }

  Map<int, int> navigationEpisodeCounts(TmdbState? metadata) {
    if (metadata?.identity?.isTv != true) return const {};
    final tmdb = metadata!;
    return navigationExpectedEpisodeCounts(
      seasonCounts: tmdb.seasonEpisodeCounts,
      episodesBySeason: {
        if (tmdb.selectedSeason >= 0 && tmdb.episodes.isNotEmpty)
          tmdb.selectedSeason: tmdb.episodes,
        ...tmdb.episodesBySeason,
      },
      lastAiredEpisode: tmdb.detail?['last_episode_to_air'],
    );
  }

  NavigationPlaybackSession createNavigationPlaybackSession(
    NavigationPlaybackTarget target, {
    bool collectSources = false,
  }) {
    _logNavigationCancelRequested(
      _navigationPlaybackSession,
      'session_replaced',
    );
    _navigationPlaybackSession?.cancel();
    _navigationSearchResults.clear();
    final selection = navigationPlaybackSelection;
    final sites = [
      for (final option in navigationPlaybackSources)
        if (option.enabled && selection.includes(option.site.key)) option.site,
    ];
    final service = _siteService;
    final sourceKey = activeSourceKey;
    final settings = navigationPlaybackSettings;
    late final NavigationPlaybackSession session;
    session = NavigationPlaybackSession(
      sites: sites,
      target: target,
      settings: settings,
      maxConcurrency: searchThread,
      matcher: (site, target, cancellation) => _matchNavigationSource(
        service,
        sourceKey,
        site,
        target,
        cancellation,
        collectSources: collectSources,
        preferCompleteSources: settings.preferCompleteSources,
      ),
    );
    _navigationPlaybackSession = session;
    final configured = effectiveConfig?.sites ?? const <Site>[];
    final run = identityHashCode(session);
    final watch = Stopwatch()..start();
    log.info(
      'event=matching_start run=$run mode=${session.settings.mode.name} '
      'eligible=${sites.length} configured=${configured.length} '
      'excludedChangeable=${configured.where((s) => s.indexs != 1 && s.searchable && !s.changeable).length} '
      'timeoutSeconds=${session.matchTimeout.inSeconds} '
      'maxMatchedSources=${session.settings.maxMatchedSources} '
      'preferComplete=${session.settings.preferCompleteSources} '
      'minCompleteness=${session.settings.minEpisodeCompletenessPercent} '
      'concurrency=$searchThread collectSources=$collectSources '
      'hasIdentity=${target.identity != null} '
      'season=${target.seasonNumber ?? -1} episode=${target.episodeNumber ?? -1}',
      scope: 'navigation',
    );
    final recorded = <String, NavigationSourceStage>{};
    var finishedLogged = false;
    var cancelledLogged = false;
    session.addListener(() {
      for (final source in session.sources) {
        final stage = source.stage;
        if (stage == NavigationSourceStage.queued ||
            stage == NavigationSourceStage.matching ||
            recorded[source.site.key] == stage) {
          continue;
        }
        recorded[source.site.key] = stage;
        log.info(
          'event=source_result run=$run site=${source.site.key} '
          'status=${stage.name} searchItems=${_navigationSearchResults[source.site.key]?.list.length ?? 0} '
          'reason=${source.result?.reason ?? stage.name}',
          scope: 'navigation',
        );
      }
      if (!finishedLogged && session.matchingComplete && !session.cancelled) {
        finishedLogged = true;
        final sources = session.sources;
        log.info(
          'event=matching_complete run=$run '
          'reason=${session.limitReached ? 'source_limit' : 'matching_exhausted'} '
          'retained=${collectSources ? session.collections.length : session.matches.length} '
          'matched=${sources.where((s) => s.stage == NavigationSourceStage.matched).length} '
          'noMatch=${sources.where((s) => s.stage == NavigationSourceStage.noMatch).length} '
          'timedOut=${sources.where((s) => s.stage == NavigationSourceStage.timedOut).length} '
          'failed=${sources.where((s) => s.stage == NavigationSourceStage.failed).length} '
          'cancelled=${sources.where((s) => s.stage == NavigationSourceStage.cancelled).length} '
          'elapsedMs=${watch.elapsedMilliseconds}',
          scope: 'navigation',
        );
      }
      if (!cancelledLogged && session.cancelled) {
        cancelledLogged = true;
        log.info(
          'event=matching_cancelled run=$run total=${session.sources.length} '
          'completed=${session.completedCount} '
          'matched=${session.matches.length} '
          'cancelled=${session.sources.where((s) => s.stage == NavigationSourceStage.cancelled).length} '
          'elapsedMs=${watch.elapsedMilliseconds}',
          scope: 'navigation',
        );
      }
    });
    return session;
  }

  NavigationPlaybackSearchSnapshot? navigationPlaybackSearchSnapshot(
    NavigationPlaybackSession session,
  ) {
    if (!identical(session, _navigationPlaybackSession)) return null;
    return NavigationPlaybackSearchSnapshot._(
      session.target.searchTitle.trim(),
      _siteService,
      _navigationSearchResults,
      {
        for (final source in session.sources)
          if (source.site.quickSearch) source.site.key,
      },
    );
  }

  bool acceptsNavigationSearchSnapshot(
    String keyword,
    NavigationPlaybackSearchSnapshot snapshot,
  ) =>
      identical(_siteService, snapshot._service) &&
      keyword.trim() == snapshot.keyword;

  Future<MultiSiteSearchOutcome> searchNavigationFallback(
    String keyword,
    NavigationPlaybackSearchSnapshot snapshot,
  ) {
    if (!acceptsNavigationSearchSnapshot(keyword, snapshot)) {
      return searchAll(keyword);
    }
    return _runSearchAll(
      keyword,
      prefetched: {
        for (final entry in snapshot.results.entries)
          if (!snapshot.quickSiteKeys.contains(entry.key))
            entry.key: entry.value,
      },
    );
  }

  Future<PlaybackRequest?> resolveNavigationPlaybackMatch(
    NavigationPlaybackMatch match,
    NavigationPlaybackTarget target, {
    bool Function()? isCurrent,
  }) async {
    final source = _siteService;
    final site = siteByKey(match.site.key);
    bool current() =>
        !_disposed &&
        identical(source, _siteService) &&
        site != null &&
        site.api == match.site.api &&
        !site.hide &&
        !isSiteBlocked(site.key) &&
        (isCurrent?.call() ?? true);
    if (!current()) return null;
    final route = match.routes[match.line.flag];
    final decision = await resolvePlayback(
      episodeTarget: match.episode.url,
      flag: match.line.playbackFlag,
      vodId: route?.vodId ?? match.vod.vodId,
      siteOverride: match.site,
      isCurrent: current,
    );
    if (decision?.url == null || !current()) {
      return null;
    }
    final resume = navigationResumeSeedForMatch(target, match);
    final start = resume == null
        ? null
        : ResumePositionPolicy.migrate(
            sourcePositionMs: resume.positionMs,
            sourceDurationMs: resume.durationMs,
            targetDurationMs: 0,
            sameEpisode: true,
            sourceCompleted: resume.completed,
          );
    final identity =
        target.identity ??
        match.vod.tmdb?.identity ??
        TmdbIdentity.from(
          match.vod.extra['media_type'],
          match.vod.extra['tmdb_id'],
        );
    return PlaybackRequest(
      url: decision!.url!,
      title: target.vod.vodName,
      siteKey: match.site.key,
      vodId: route?.vodId ?? match.vod.vodId,
      vodName: match.vod.vodName,
      vodYear: match.vod.vodYear,
      episodeName: match.episode.name,
      episodeTarget: match.episode.url,
      flag: match.line.flag,
      playbackFlag: match.line.playbackFlag,
      headers: decision.headers?.asRequestHeaders ?? const {},
      qualities: decision.qualities,
      qualityIndex: decision.qualityIndex,
      subtitles: decision.subs,
      subtitleHeaders: decision.assetHeaders?.asRequestHeaders ?? const {},
      danmaku: decision.danmaku,
      parseSources: decision.parseSources,
      parseSource: decision.parseSource,
      playLines: match.lines,
      lineRoutes: {
        for (final line in match.lines)
          line.flag:
              match.routes[line.flag] ??
              SwapLineRoute(
                siteKey: match.site.key,
                siteName: match.site.name,
                vodId: match.vod.vodId,
              ),
      },
      episodeIndex: match.episodeIndex,
      vodPic: match.vod.vodPic,
      sourceKey: activeSourceKey,
      startPosition: start == null
          ? null
          : Duration(milliseconds: start.positionMs),
      resumeSeed: resume,
      tmdb: TmdbPlaybackIdentity.of(
        identity: identity,
        episode: match.episode,
        flagKey: match.line.flag,
        seasonNumber: match.seasonNumber ?? -1,
        episodeNumber: match.episodeNumber ?? -1,
      ),
    );
  }

  void cancelNavigationPlayback([
    NavigationPlaybackSession? owner,
    String reason = 'explicit_cancel',
  ]) {
    if (owner != null && !identical(owner, _navigationPlaybackSession)) return;
    final previous = _navigationPlaybackSession;
    _logNavigationCancelRequested(previous, reason);
    _navigationPlaybackSession = null;
    previous?.cancel();
    _navigationSearchResults.clear();
  }

  void _logNavigationCancelRequested(
    NavigationPlaybackSession? session,
    String reason,
  ) {
    if (session == null || session.cancelled) return;
    log.info(
      'event=cancel_requested run=${identityHashCode(session)} '
      'reason=$reason total=${session.sources.length} '
      'completed=${session.completedCount} '
      'pending=${session.sources.length - session.completedCount} '
      'matched=${session.matches.length}',
      scope: 'navigation',
    );
  }

  Future<NavigationSourceMatchResult> _matchNavigationSource(
    SiteService? service,
    String sourceKey,
    Site site,
    NavigationPlaybackTarget target,
    RequestCancellation cancellation, {
    required bool collectSources,
    required bool preferCompleteSources,
  }) async {
    bool current() =>
        !_disposed &&
        !cancellation.isCancelled &&
        identical(service, _siteService) &&
        sourceKey == activeSourceKey &&
        !isSiteBlocked(site.key);
    if (service == null || !current()) {
      throw AppError(AppErrorKind.siteCancelled, '播放来源已变化');
    }
    if (site.type == SiteType.spider) {
      await cancellation.bind(
        service.router.prepareAvailability([site], foreground: true),
      );
    }
    cancellation.throwIfCancelled();
    if (!current()) throw AppError(AppErrorKind.siteCancelled, '播放来源已变化');
    final search = await service.search(
      site,
      keyword: target.searchTitle,
      quick: site.quickSearch,
      useCache: false,
      cache: false,
      cancellation: cancellation,
    );
    final results = search.value.list;
    if (!current()) throw AppError(AppErrorKind.siteCancelled, '播放来源已变化');
    _navigationSearchResults[site.key] = search.value.copyWith(
      list: List.unmodifiable(results),
    );
    for (final listed in results) {
      cancellation.throwIfCancelled();
      if (!current()) throw AppError(AppErrorKind.siteCancelled, '播放来源已变化');
      final targetIdentity =
          target.identity ??
          target.vod.tmdb?.identity ??
          TmdbIdentity.from(
            target.vod.extra['media_type'],
            target.vod.extra['tmdb_id'],
          );
      final listedIdentity =
          listed.tmdb?.identity ??
          TmdbIdentity.from(
            listed.extra['media_type'],
            listed.extra['tmdb_id'],
          );
      if (targetIdentity != null &&
          listedIdentity != null &&
          targetIdentity != listedIdentity) {
        continue;
      }
      if (targetIdentity == null || listedIdentity == null) {
        if (TmdbCacheKey.normalizeSourceTitle(target.searchTitle) !=
            TmdbCacheKey.normalizeSourceTitle(listed.vodName)) {
          continue;
        }
      }
      try {
        if (listed.isFolder) {
          final expanded = await cancellation.bind(
            service.folderPlaybackLines(site, listed, isCurrent: current),
          );
          if (collectSources) {
            final collection = collectNavigationSources(
              target: target,
              site: site,
              vod: listed,
              lines: expanded.lines,
              routes: expanded.routes,
            );
            if (collection != null) {
              return NavigationSourceMatchResult(
                searchResults: results,
                collection: collection,
              );
            }
            continue;
          }
          final match = matchNavigationPlayback(
            target: target,
            site: site,
            vod: listed,
            lines: expanded.lines,
            preferCompleteSources: preferCompleteSources,
          );
          if (match != null) {
            return NavigationSourceMatchResult(
              searchResults: results,
              match: NavigationPlaybackMatch(
                site: match.site,
                vod: match.vod,
                lines: match.lines,
                line: match.line,
                episodeIndex: match.episodeIndex,
                confidence: match.confidence,
                routes: expanded.routes,
                seasonNumber: match.seasonNumber,
                episodeNumber: match.episodeNumber,
              ),
            );
          }
          continue;
        }
        final detail = await service.probeDetail(
          site,
          listed.vodId,
          identity: VodIdentityHint(
            vodId: listed.vodId,
            vodName: listed.vodName,
          ),
          cancellation: cancellation,
          isCurrent: current,
        );
        for (final vod in detail.value.list) {
          if (collectSources) {
            final collection = collectNavigationSources(
              target: target,
              site: site,
              vod: vod,
              lines: playLinesOf(vod),
            );
            if (collection != null) {
              return NavigationSourceMatchResult(
                searchResults: results,
                collection: collection,
              );
            }
            continue;
          }
          final match = matchNavigationPlayback(
            target: target,
            site: site,
            vod: vod,
            lines: playLinesOf(vod),
            preferCompleteSources: preferCompleteSources,
          );
          if (match != null) {
            return NavigationSourceMatchResult(
              searchResults: results,
              match: match,
            );
          }
        }
      } on AppError catch (error) {
        if (cancellation.isCancelled || !current()) rethrow;
        log.warning(
          '自动换源详情失败 site=${site.key} ${error.logLine}',
          scope: 'navigation',
        );
      }
    }
    return NavigationSourceMatchResult(
      searchResults: results,
      reason: collectSources ? '未找到可靠匹配的作品线路' : '未找到可靠匹配的目标集',
    );
  }
}
