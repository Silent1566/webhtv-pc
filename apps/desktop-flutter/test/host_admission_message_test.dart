/// 加固壳「宿主准入」信封的端到端文案契约。
///
/// 为什么值得单独一条：sidecar 的 `ERROR_UNSUPPORTED` 在 Dart 侧只按 code 分类，
/// 真正让用户看懂「为什么这个源不出内容」的是 **message 原样透传**。这条测试盯住三件事：
/// 分类没被吞成 `unknown`、原生库原因没有被文案层改写、路径指引（改用安卓环境）在。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/ipc_protocol.dart';

void main() {
  // 与 CatVodSpiderAdapter.rejectHostAdmission 的文案同源：改一边必须改另一边。
  const hostAdmission =
      '该站源需要它自带的安卓原生加固库放行才出内容（homeContent 返回 '
      'hostAdmission=pending）；桌面端没有可加载的 ARM 原生库。'
      '请在「配置导入与管理 → 在安卓环境运行此配置」中改用已连接的安卓设备运行。';

  test('hostAdmission 的不可用理由原样到达用户文案', () {
    final error = SpiderError(
      code: SpiderErrorCode.unsupported,
      message: hostAdmission,
      siteKey: 'PianDan',
    ).toAppError(detail: '方法=home site=PianDan');

    expect(error.kind, AppErrorKind.siteUnsupported);
    expect(error.retryable, isFalse, reason: '换运行环境才有救，重试同一个宿主没用');
    expect(error.userMessage, contains('hostAdmission=pending'));
    expect(error.userMessage, contains('原生加固库'));
    expect(error.userMessage, contains('在安卓环境运行此配置'));
  });

  test('占位信封的假影片文案不会出现在用户可见理由里', () {
    final error = SpiderError(
      code: SpiderErrorCode.unsupported,
      message: hostAdmission,
      siteKey: 'PianDan',
    ).toAppError();

    // 适配层拦下的正是这条占位；它若漏进理由，用户会以为还在加载。
    expect(error.userMessage, isNot(contains('爬虫组件加载中')));
    expect(error.userMessage, isNot(contains('__host_pending__')));
  });
}
