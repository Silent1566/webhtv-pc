/// 打开一条历史记录对应的**详情页**（不是续播）：一处实现，多处调用。
///
/// 调用点：历史页的整卡点击（设置 = 进详情时）、首页「查看详情」按钮。
///
/// 语义约束：
/// - **优先用这条记录自己的站点**（= 用户上次看这部片用的播放源）：先切站点，
///   再带着线路 / 集 / 进度进详情，于是详情页里的线路与选集默认停在原处；
/// - 记录来自**别的配置源**时，交给既有的跨源流程（它自己会先试原配置，再在
///   当前源里找替代站点），这里只声明「我要详情」，不让用户设置把它变成起播；
/// - 站点已不在当前配置中时以导航详情兜底，不拿旧站点 ID 请求当前站点。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_error.dart';
import '../core/playback_request.dart';
import '../core/push_parser.dart';
import '../services/detail_entry_trace.dart';
import '../services/storage.dart';
import '../state/app_state.dart';
import 'async_action_feedback.dart';
import 'browse_pages.dart';
import 'history_cross_source.dart';
import 'history_resume_seed.dart';
import 'push_detail_page.dart';
import 'toast.dart';

Future<void> openHistoryDetail(
  BuildContext context,
  AppState state,
  PlaybackHistory item,
) async {
  if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) return;
  if (state.isHistoryReadOnly(item)) {
    showToast('云端历史尚未匹配到本地播放源；导入对应源后才能查看详情或续播。');
    return;
  }
  final entryTrace = DetailEntryTrace.start(state.log);
  try {
    if (state.isHistoryFromOtherSource(item)) {
      await openHistoryFromOtherSource(
        context,
        state,
        item,
        // 按钮上写着「查看详情」，就不能因为用户把整卡点击设成「直接播」而起播。
        wantsPlayOverride: false,
        entryTrace: entryTrace,
      );
      return;
    }
    // 推送记录不属于任何配置站点（合成站点键 [pushSiteKey]）：它没有详情页可进，
    // 「这条片子是什么」只能靠手动指定元数据，所以别掉进下面的「站点已不在」。
    // 推送源还在配置里时，这条记录就是一条普通站点记录：走下面的标准路径
    // （选中站点 → 普通详情页）。只有源被删掉/改名了，才需要兜底页。
    if (item.siteKey == pushSiteKey) {
      // 推送记录没有站点详情可进：它的"详情页"就是推送详情（剧名/元数据/地址/
      // 播放与再匹配都在那里），与刚推送时进入的是同一页。
      final resumed = item.positionMs > 5000 && !item.completed
          ? Duration(milliseconds: item.positionMs)
          : null;
      final target = item.episodeId.trim().isEmpty
          ? item.vodId
          : item.episodeId;
      entryTrace.finish('push_landing');
      await openPushLanding(
        context,
        state,
        PlaybackRequest(
          url: target,
          title: item.vodName,
          siteKey: pushSiteKey,
          vodId: item.vodId,
          vodName: item.vodName,
          episodeName: item.episodeName.isEmpty
              ? item.vodName
              : item.episodeName,
          flag: item.flag.isEmpty ? pushSourceName : item.flag,
          startPosition: resumed,
        ),
        // 历史记录的片名就是当初的剧名：带进详情页，别让推送源的英文名/URL 覆盖它。
        parsed: parsePushFields(url: target, title: item.vodName),
      );
      return;
    }
    // 查**合并后**的站点集合：本地爬虫源只在那里，用 state.config 会让一条本地源
    // 播出来的记录直接落进「站点已不在当前配置中」。
    final site = entryTrace.lookup(
      () => state.siteInActiveSource(item.siteKey),
      crossSource: false,
    );
    entryTrace.sourceReady(found: site != null);
    final feedback = AsyncActionFeedback.begin(
      context,
      '正在打开详情：${item.vodName}',
    );
    if (feedback == null) return;
    try {
      if (site != null) await state.selectSite(site);
      if (!context.mounted || !feedback.isCurrent) return;
      final vod = await state.historyDetailVod(
        item,
        site: site,
        isCurrent: () => context.mounted && feedback.isCurrent,
      );
      if (!context.mounted || !feedback.isCurrent) return;
      final keepResume = site == null || vod.vodId == item.vodId;
      feedback.dismiss();
      entryTrace.routePushed();
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(
            state: state,
            entryTrace: entryTrace,
            vod: vod,
            // 原资源继续带所点那一集；若已证实旧分享属于别的作品，不迁移其集与进度。
            historyFlag: keepResume ? item.flag : '',
            historyEpisodeId: keepResume ? item.episodeId : '',
            // 进度也要传：`_play` 里那条「查本机历史」的路子依赖当前站点，
            // 站点被换过（同 url 不同 key、或配置重导入）就落空 → 从头播。
            resumeSeed: keepResume ? resumeSeedOf(item) : null,
          ),
        ),
      );
    } catch (error) {
      if (context.mounted && feedback.isCurrent) {
        feedback.dismiss();
        showToast(
          error is AppError ? error.userMessage : '$error',
          kind: ToastKind.error,
        );
      }
    } finally {
      feedback.close();
    }
  } finally {
    entryTrace.finish('action_end');
  }
}
