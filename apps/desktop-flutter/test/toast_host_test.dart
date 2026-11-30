/// 右下角浮动通知在生产挂载位置的行为回归。
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/toast.dart';
import 'package:webhtv_pc/ui/tokens.dart';

/// 页面侧被点中的次数：用来证明通知没有把整屏的点击吃掉。
int _pageTaps = 0;

ValueKey<String> _toastKey(int id) => ValueKey<String>('app-toast-$id');

ValueKey<String> _closeKey(int id) => ValueKey<String>('app-toast-close-$id');

/// 挂一棵「页面 + 通知宿主」的树，和 `app.dart` 里的挂法一致。
Future<void> _pumpHost(
  WidgetTester tester, {
  Widget? page,
  VoidCallback? onUnhandledAltN,
}) async {
  _pageTaps = 0;
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.keyN &&
              HardwareKeyboard.instance.isAltPressed) {
            onUnhandledAltN?.call();
          }
          return KeyEventResult.ignored;
        },
        child: ToastKeyboardScope(
          child: Stack(
            fit: StackFit.expand,
            children: [child ?? const SizedBox.shrink(), const ToastHost()],
          ),
        ),
      ),
      home:
          page ??
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _pageTaps++,
            child: const ColoredBox(color: Color(0xFF101010)),
          ),
    ),
  );
}

/// 走完入场动画（`AppMotion.base`）。入场期间卡片有位移，取坐标前必须先走完。
Future<void> _settleEntrance(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(AppMotion.base);
}

/// 真实鼠标悬停：必须是 `PointerDeviceKind.mouse` 且**不按下**。
Future<TestGesture> _mouseAt(WidgetTester tester, Offset at) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  await tester.pump();
  await mouse.moveTo(at);
  await tester.pump();
  return mouse;
}

Future<void> _focusNewestToast(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await tester.pump();
}

void main() {
  setUp(dismissAllToasts);

  testWidgets('info 通知到时自动关闭（15 秒）', (tester) async {
    await _pumpHost(tester);
    final id = showToast('已保存配置');
    await _settleEntrance(tester);
    expect(find.byKey(_toastKey(id)), findsOneWidget);

    await tester.pump(const Duration(seconds: 14));
    expect(
      find.byKey(_toastKey(id)),
      findsOneWidget,
      reason: '默认驻留 15 秒，14 秒时不该消失',
    );

    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pumpAndSettle();
    expect(find.byKey(_toastKey(id)), findsNothing);
  });

  testWidgets('error 通知驻留 30 秒后自动关闭（info 的两倍）', (tester) async {
    await _pumpHost(tester);
    final id = showToast('源站不可用', kind: ToastKind.error);
    await _settleEntrance(tester);

    // 29 秒时还在：错误要比 info 的 15 秒长一倍，不能提前收走用户还没读完的原因。
    await tester.pump(const Duration(seconds: 29));
    expect(
      find.byKey(_toastKey(id)),
      findsOneWidget,
      reason: '错误驻留 30 秒，29 秒时不该消失',
    );

    // 越过 30 秒即自动关闭，把右下角的集数卡片与「并入」按钮让出来。
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pumpAndSettle();
    expect(
      find.byKey(_toastKey(id)),
      findsNothing,
      reason: '30 秒到时自己让开右下角，不必等用户手动收',
    );
  });

  // 回归：平台的「减少动态效果」（无障碍 / GTK 关闭动画）会让默认的
  // `AnimationController` 把时长压到 **5%**，30 秒的错误通知 1.5 秒就消失——
  // 用户看到的就是「文字还没看清就没了」。倒计时是计时器，必须 `preserve`。
  testWidgets('平台开启「减少动态效果」时驻留时长不被压缩', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );

    await _pumpHost(tester);
    final id = showToast('源站不可用', kind: ToastKind.error);
    await _settleEntrance(tester);

    await tester.pump(const Duration(seconds: 29));
    expect(
      find.byKey(_toastKey(id)),
      findsOneWidget,
      reason: '减动态只该缩短入场/退场动画，不该把 30 秒的阅读时间压成 1.5 秒',
    );

    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pumpAndSettle();
    expect(find.byKey(_toastKey(id)), findsNothing);
  });

  testWidgets('悬停暂停倒计时，移开后继续', (tester) async {
    await _pumpHost(tester);
    final id = showToast('已复制到剪贴板');
    await _settleEntrance(tester);

    final mouse = await _mouseAt(
      tester,
      tester.getCenter(find.byKey(_toastKey(id))),
    );
    await tester.pump(const Duration(seconds: 20));
    expect(
      find.byKey(_toastKey(id)),
      findsOneWidget,
      reason: '悬停期间倒计时暂停，超过 15 秒也不该关闭',
    );

    await mouse.moveTo(const Offset(AppSpace.md, AppSpace.md));
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(
      find.byKey(_toastKey(id)),
      findsNothing,
      reason: '移开后从暂停处继续，剩余时间走完即关闭',
    );
  });

  testWidgets('普通动作保留键，退场期间重复点击只执行一次', (tester) async {
    await _pumpHost(tester);
    var fired = 0;
    var dismissed = 0;
    const actionKey = ValueKey('detail-swap-source');
    final id = showToast(
      '当前源已失效',
      kind: ToastKind.error,
      detail: '错误码：network',
      action: AppToastAction(
        label: '换源',
        key: actionKey,
        onPressed: () => fired++,
      ),
      onDismiss: () => dismissed++,
    );
    await _settleEntrance(tester);

    expect(find.text('换源'), findsOneWidget);
    expect(find.text('错误码：network'), findsOneWidget);

    final action = find.byKey(actionKey);
    await tester.tap(action);
    await tester.tap(action);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(fired, 1);
    expect(find.byKey(_toastKey(id)), findsNothing);
    expect(dismissed, 0, reason: '动作按钮不是"关掉它"，不触发 onDismiss');
  });

  testWidgets('窄窗大字时动作换行且可用键盘和鼠标触发', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(280, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.textScaleFactorTestValue = 2;
    addTearDown(dispatcher.clearTextScaleFactorTestValue);

    var pageActivations = 0;
    var unhandledAltN = 0;
    await _pumpHost(
      tester,
      onUnhandledAltN: () => unhandledAltN++,
      page: Center(
        child: TextButton(
          autofocus: true,
          onPressed: () => pageActivations++,
          child: const Text('页面按钮'),
        ),
      ),
    );
    await _focusNewestToast(tester);
    expect(unhandledAltN, 1);
    var oldDismissals = 0;
    final oldId = showToast(
      '旧通知',
      duration: Duration.zero,
      onDismiss: () => oldDismissals++,
    );
    const retryKey = ValueKey('toast-retry');
    const logsKey = ValueKey('toast-logs');
    const ignoreKey = ValueKey('toast-ignore');
    var retries = 0;
    var logOpens = 0;
    var ignores = 0;
    var dismissals = 0;
    final id = showToast(
      '启动失败',
      kind: ToastKind.error,
      duration: Duration.zero,
      action: AppToastAction(
        label: '重试',
        icon: Icons.refresh,
        key: retryKey,
        onPressed: () => retries++,
      ),
      secondaryActions: [
        AppToastAction(
          label: '查看日志',
          icon: Icons.article_outlined,
          key: logsKey,
          dismissOnPressed: false,
          onPressed: () => logOpens++,
        ),
        AppToastAction(label: '忽略', key: ignoreKey, onPressed: () => ignores++),
      ],
      onDismiss: () => dismissals++,
    );
    await _settleEntrance(tester);

    final retry = find.byKey(retryKey).hitTestable();
    final logs = find.byKey(logsKey).hitTestable();
    expect(retry, findsOneWidget);
    expect(logs, findsOneWidget);
    final shortcutHint = find.text('Alt+N 聚焦最新通知');
    expect(shortcutHint, findsOneWidget);
    final liveRegion = find.ancestor(
      of: shortcutHint,
      matching: find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.liveRegion == true,
      ),
    );
    expect(
      tester.getSemantics(liveRegion).getSemanticsData().hint,
      '按 Alt+N 聚焦最新通知',
    );
    expect(
      tester.getRect(logs).top,
      greaterThanOrEqualTo(tester.getRect(retry).bottom),
    );
    expect(tester.takeException(), isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(pageActivations, 1);

    await _focusNewestToast(tester);
    expect(unhandledAltN, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(logOpens, 1);
    expect(retries, 0);
    expect(find.byKey(_toastKey(id)), findsOneWidget);

    await tester.tap(find.byKey(ignoreKey), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(ignores, 1);
    expect(dismissals, 0);
    expect(find.byKey(_toastKey(id)), findsNothing);
    expect(find.byKey(_toastKey(oldId)), findsOneWidget);

    await _focusNewestToast(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(_toastKey(oldId)), findsNothing);
    expect(oldDismissals, 1);
  });

  testWidgets('键盘在通知内操作时停表，离开后沿用鼠标暂停契约', (tester) async {
    final pageFocus = FocusNode();
    addTearDown(pageFocus.dispose);
    await _pumpHost(
      tester,
      page: Center(
        child: TextButton(
          focusNode: pageFocus,
          autofocus: true,
          onPressed: () {},
          child: const Text('页面按钮'),
        ),
      ),
    );
    var opened = 0;
    var dismissed = 0;
    final id = showToast(
      '没有可恢复会话',
      duration: const Duration(seconds: 4),
      secondaryActions: [
        AppToastAction(
          label: '查看日志',
          dismissOnPressed: false,
          onPressed: () => opened++,
        ),
      ],
      onDismiss: () => dismissed++,
    );
    await _settleEntrance(tester);
    await tester.pump(const Duration(seconds: 3));

    await _focusNewestToast(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(opened, 1);
    expect(dismissed, 0);

    final toast = find.byKey(_toastKey(id));
    final logsCenter = tester.getCenter(find.text('查看日志'));
    final mouse = await _mouseAt(tester, logsCenter);
    const outside = Offset(AppSpace.md, AppSpace.md);
    await mouse.moveTo(outside);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(toast, findsOneWidget, reason: '鼠标移开时，键盘仍在操作通知');

    await mouse.moveTo(logsCenter);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(pageFocus.hasFocus, isTrue, reason: '通知内的 Tab 不应把焦点困在卡片');
    await tester.pump(const Duration(seconds: 5));
    expect(toast, findsOneWidget, reason: '键盘离开时，鼠标仍悬停在通知上');

    await mouse.moveTo(outside);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(toast, findsNothing, reason: '两种输入均离开后只走完剩余时间');
    expect(dismissed, 1);
  });

  testWidgets('关闭按钮调用 onDismiss', (tester) async {
    await _pumpHost(tester);
    var dismissed = 0;
    final id = showToast('已刷新', onDismiss: () => dismissed++);
    await _settleEntrance(tester);

    await tester.tap(find.byKey(_closeKey(id)));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(dismissed, 1);
    expect(find.byKey(_toastKey(id)), findsNothing);
  });

  testWidgets('卡片之外的透明区域不拦截点击', (tester) async {
    await _pumpHost(tester);
    final id = showToast('浮在右下角');
    await _settleEntrance(tester);

    final card = tester.getRect(find.byKey(_toastKey(id)));
    // 卡片左边、同一行高的空白：仍然属于宿主的盒子，但那里什么都没有画。
    await tester.tapAt(Offset(80, card.center.dy));
    await tester.pump();
    expect(_pageTaps, 1, reason: '透明区域必须让点击穿过去');

    await tester.tapAt(card.center);
    await tester.pump();
    expect(_pageTaps, 1, reason: '卡片本体吸收点击，不漏到页面');
  });

  testWidgets('可见栈上限 4，更早的被挤掉并回调 onDismiss', (tester) async {
    await _pumpHost(tester);
    var droppedDismissed = 0;
    final ids = <int>[];
    for (var i = 0; i < 5; i++) {
      ids.add(
        showToast('通知 $i', onDismiss: i == 0 ? () => droppedDismissed++ : null),
      );
    }
    await _settleEntrance(tester);

    expect(find.byKey(_toastKey(ids[0])), findsNothing);
    for (final id in ids.skip(1)) {
      expect(find.byKey(_toastKey(id)), findsOneWidget);
    }
    expect(droppedDismissed, 1);

    // 新的在最下方。
    final newest = tester.getRect(find.byKey(_toastKey(ids.last)));
    final older = tester.getRect(find.byKey(_toastKey(ids[ids.length - 2])));
    expect(newest.bottom, greaterThan(older.bottom));
  });

  testWidgets('可见栈使用最高底部避让，并在卡片关闭后还原', (tester) async {
    const height = 600.0;
    const safeBottom = 18.0;
    const recoveryClearance = 104.0;
    const otherClearance = 68.0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(720, height);
    tester.view.padding = const FakeViewPadding(bottom: safeBottom);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(dispatcher.clearTextScaleFactorTestValue);
    await _pumpHost(tester);

    Rect card(int id) => tester.getRect(find.byKey(_toastKey(id)));
    final ordinary = showToast('常规通知', duration: Duration.zero);
    await _settleEntrance(tester);
    final defaultBottom = height - safeBottom - kToastInset;
    expect(card(ordinary).bottom, defaultBottom);

    final recovery = showToast(
      '会话恢复',
      bottomClearance: recoveryClearance,
      duration: Duration.zero,
    );
    final newer = toastCenter.show(
      '较新的通知',
      bottomClearance: otherClearance,
      duration: Duration.zero,
    );
    await _settleEntrance(tester);
    expect(card(newer).bottom, height - safeBottom - recoveryClearance);
    expect(card(recovery).bottom, lessThan(card(newer).top));
    expect(card(ordinary).bottom, lessThan(card(recovery).top));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(_closeKey(recovery)));
    await tester.pumpAndSettle();
    expect(card(newer).bottom, height - safeBottom - otherClearance);

    dismissToast(newer);
    await tester.pump();
    expect(card(ordinary).bottom, defaultBottom);

    final smaller = showToast(
      '不缩小默认留白',
      bottomClearance: kToastInset - 1,
      duration: Duration.zero,
    );
    await _settleEntrance(tester);
    expect(card(smaller).bottom, defaultBottom);
  });

  testWidgets('日志对话框只隐藏来源通知，原重叠位置的关闭按钮可点击', (tester) async {
    late BuildContext pageContext;
    await _pumpHost(
      tester,
      page: Builder(
        builder: (context) {
          pageContext = context;
          return const SizedBox.shrink();
        },
      ),
    );
    var ordinaryActions = 0;
    final ordinary = showToast(
      '常规通知',
      duration: Duration.zero,
      action: AppToastAction(
        label: '常规动作',
        dismissOnPressed: false,
        onPressed: () => ordinaryActions++,
      ),
    );
    const dialogCloseKey = ValueKey('log-dialog-close');
    var logOpens = 0;
    var dismissed = 0;
    late final int recovery;
    late final Rect recoveryBounds;
    recovery = showToast(
      '会话恢复',
      bottomClearance: 104,
      duration: Duration.zero,
      onDismiss: () => dismissed++,
      secondaryActions: [
        AppToastAction(
          label: '查看日志',
          dismissOnPressed: false,
          onPressed: () async {
            logOpens++;
            toastCenter.setHidden(recovery, true);
            try {
              await showDialog<void>(
                context: pageContext,
                builder: (context) => Stack(
                  children: [
                    Positioned(
                      left: recoveryBounds.left + 16,
                      top: recoveryBounds.top + 4,
                      child: TextButton(
                        key: dialogCloseKey,
                        autofocus: true,
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('关闭日志'),
                      ),
                    ),
                  ],
                ),
              );
            } finally {
              toastCenter.setHidden(recovery, false);
            }
          },
        ),
      ],
    );
    await _settleEntrance(tester);
    final recoveryCard = find.byKey(_toastKey(recovery));
    final ordinaryCard = find.byKey(_toastKey(ordinary));
    recoveryBounds = tester.getRect(recoveryCard);
    final recoveryState = tester.state(recoveryCard);

    await _focusNewestToast(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(logOpens, 1);
    final dialogClose = find.byKey(dialogCloseKey);
    expect(recoveryBounds.contains(tester.getCenter(dialogClose)), isTrue);
    expect(dialogClose.hitTestable(), findsOneWidget);
    expect(recoveryCard, findsNothing);
    expect(ordinaryCard.hitTestable(), findsOneWidget);
    final viewHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(tester.getRect(ordinaryCard).bottom, viewHeight - kToastInset);
    expect(dismissed, 0);

    await _focusNewestToast(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(ordinaryActions, 1);
    expect(logOpens, 1);

    await tester.tap(dialogClose);
    await tester.pumpAndSettle();
    expect(dialogClose, findsNothing);
    expect(tester.state(recoveryCard), same(recoveryState));
    expect(tester.getRect(recoveryCard).bottom, recoveryBounds.bottom);
    expect(dismissed, 0);
  });

  testWidgets('隐藏通知不可聚焦，仍按剩余时间超时', (tester) async {
    final pageFocus = FocusNode();
    addTearDown(pageFocus.dispose);
    var unhandledAltN = 0;
    await _pumpHost(
      tester,
      onUnhandledAltN: () => unhandledAltN++,
      page: Focus(
        focusNode: pageFocus,
        autofocus: true,
        child: const SizedBox(),
      ),
    );
    var dismissals = 0;
    final id = showToast(
      '定时通知',
      duration: const Duration(seconds: 4),
      onDismiss: () => dismissals++,
    );
    await _settleEntrance(tester);
    await tester.pump(const Duration(seconds: 3));
    await _focusNewestToast(tester);
    await _mouseAt(tester, tester.getCenter(find.byKey(_toastKey(id))));
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(_toastKey(id)), findsOneWidget);

    toastCenter.setHidden(id, true);
    await tester.pump();
    expect(find.byKey(_toastKey(id)), findsNothing);
    expect(dismissals, 0);
    expect(toastCenter.toasts.single.id, id);
    pageFocus.requestFocus();
    await tester.pump();
    await _focusNewestToast(tester);
    expect(unhandledAltN, 1);

    await tester.pump(const Duration(milliseconds: 400));
    expect(toastCenter.toasts.single.id, id);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(AppMotion.base);
    await tester.pump(AppMotion.base);
    await tester.pump();
    expect(toastCenter.toasts, isEmpty);
    expect(dismissals, 1);

    var updates = 0;
    void recordUpdate() => updates++;
    toastCenter.addListener(recordUpdate);
    addTearDown(() => toastCenter.removeListener(recordUpdate));
    toastCenter.setHidden(id, false);
    toastCenter.setHidden(id, true);
    expect(updates, 0);
  });

  testWidgets('模态维持 Tab 循环，Alt+N 可明确进入 Overlay 外的通知', (tester) async {
    late BuildContext pageContext;
    final dialogFocus = FocusNode();
    addTearDown(dialogFocus.dispose);
    await _pumpHost(
      tester,
      page: Builder(
        builder: (context) {
          pageContext = context;
          return const SizedBox.shrink();
        },
      ),
    );
    showDialog<void>(
      context: pageContext,
      builder: (_) => AlertDialog(
        content: TextButton(
          focusNode: dialogFocus,
          autofocus: true,
          onPressed: () {},
          child: const Text('模态按钮'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final id = showToast('浮在所有路由与对话框之上', duration: Duration.zero);
    await _settleEntrance(tester);
    expect(tester.takeException(), isNull);
    expect(find.byKey(_closeKey(id)), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(dialogFocus.hasFocus, isTrue);

    await _focusNewestToast(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(_toastKey(id)), findsNothing);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(dialogFocus.hasFocus, isTrue);
  });
}
