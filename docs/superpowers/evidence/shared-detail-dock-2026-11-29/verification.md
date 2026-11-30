# 浏览详情共享导航最终验收

验收日期2026-11-29，工作区wt/dev3。用户批准详情可唤出主导航、点击后实际回到目标主页面；播放器和模态界面排除，原详情顶部操作保留。本轮未实施设置首页宽度建议。

## 独立Lead验证

| 检查 | 结果 | 证据 |
|---|---|---|
| 改动前4套基线 | 79通过、2可选截图跳过、exit0 | .local/detail-dock-evidence/lead/baseline.log |
| 最终22个相关测试文件 | **291通过、0失败、2可选截图跳过、exit0** | .local/detail-dock-evidence/lead/final-acceptance.log |
| 全部11个改动Dart文件静态分析 | **No issues found** | 同上 |
| 全部11文件格式检查 | **11 files / 0 changed** | 同上 |
| 11个冻结源文件/测试哈希 | 全部一致 | lead/final-source-sha256.json |
| 11张归档PNG及原图哈希 | 全部一致 | captures.json |
| 前轮保护后的历史151文件 | 当前递归哈希仍一致、无再次写入 | Lead最终只读核对 |

最终独立job bash-073dcef9c3684906整体exit0。2项跳过仅是原自动隐藏用例的暗/亮可选截图环境开关；实际源详情、人物、纯TMDB、单集、路由返回、播放器和模态交互均有运行证据。不是全仓库全部测试。测试使用硬盘TMPDIR/TMP/TEMP、本地既有mpv依赖和共享flock串行，未使用/tmp承载测试临时输出。

## 实现边界

- 新ShellNavigationHost在根Navigator上方持有会话状态；AppShell绑定准确原生路由／Navigator，保留其State与身份。
- 浮条视图仍在各路由内部；没有盖在Navigator所有页面和弹窗上方的全局导航层。
- 四个页面适配：正常站源DetailPage、TmdbDetailPage、TmdbPersonPage、EpisodeDetailsPage。只加页面包装与主滚动末尾96px，不缩小视口、不新增主顶栏。无有效绑定的独立页面额外尾距为0。
- 详情点击任一目的地或当前项，按原生所属路由链退回准确主页面再执行原回调；不是修改被遮住的底层选中项。原搜索关键字清理、设置分类重入和点播进入策略保留。
- ShellDock／ShellDockAutoHide／ShellDockInsets与本轮开始快照字节一致：半透明、真正叠加、双层感应、计时、键盘与材质未重做。

## 实际行为覆盖

- 同Navigator与嵌套Navigator、主路由并非isFirst、多层详情、同当前项退出、全部八目标实际可见、旧AppShell身份保留。
- 正常Back只退一层，人物到源详情返回时原非零滚动位置保留；主动Dock退出时清理旧详情状态。
- 原生模态、确认框和照片查看器遮罩阻止底部导航点击、Tab焦点与缓存回调；遮罩下面允许原浮条保持挂载以保留State／滚动／焦点状态。
- 实际PlayerPage在详情上方没有可见主导航且尾距0；媒体IO使用受控夹具，未声称播放成功解码。
- 双层150ms停留／底部24px唤出与真实Tab、主题、追剧角标、原设置/搜索策略保持。
- 原生返回否决、祖先模态遮挡、快速两次有效回调、根Binding/Host销毁与待完成pop都不切换失效根页面。
- 已发出的详情HTTP响应在退出后才返回，仍保持idle/null、不重新显示详情。
- 实际推荐onOpenItem→快搜→子详情→Dock多层退出，父恢复loadDetail确实开始（转发序列origin/child/origin），但在网络派发前被代次失效阻止；源HTTP仍1次。此用例不是把未使用Completer伪称为迟到HTTP，真实迟到HTTP由独立用例验证。

## 复核发现并关闭的问题

1. 初版非current路由直接移除Dock，破坏原弹层下的浮条State／几何。保留原路由局部挂载、由原生遮罩隔离与激活current校验处理，原失败用例及新State/滚动/焦点用例通过。
2. 单集详情新浮条最初位于Escape CallbackShortcuts外，Tab到浮条后Escape不返回。相同实际Tab用例在旧包装位置0通过/2失败；改为原CallbackShortcuts→PopScope→ShellNavigationPage，加载中/完成两种均通过，上一人物State/scroll180和取消语义保留。350ms固定退场等待曾不足，最终使用原生动画完成等待，未靠加延时掩盖缺陷。
3. 实际单集API使用rootNavigator:true，而绑定页可位于嵌套Navigator，最初可能只切底层根页面却留单集遮挡。两个真实API用例均先失败，再经私有有限祖先路由锚点链修复，保留内外非首路由身份、实际HistoryPage可见、清理一次。祖先否决、遮挡和销毁均重新验证。未修改单集原生rootNavigator入口。
4. 一次原all8测试遇到既有5秒真实IO排帧超时；保留失败日志，未加大时限或新增skip，未改生产代码；原样单独与整套稳定复跑均通过。
5. 新测试的短SingleChildScrollView自然收缩被误判为SafeArea高度问题；改用长夹具验证完整视口，保留额外尾距0/96的精确断言，无生产高度补丁。

独立只读复核完整源差异、11张实际图、真实路由和异步用例，以上两个P2缺陷均有原始RED与最终GREEN并已关闭；无已知未路由的本轮问题。最终完整Lead回执已由独立复核在同一final-review.md的第3/3轮附记读取确认：本轮范围SHIP、0未解决问题；初次FIX及两个P2的失败与修复历史完整保留。

## 视觉取证时序与限制

Source/Person四组Before在接入前真实采集；After使用相同本地数据、主题、视口和原生AppBar。两张暗色hidden After与Before字节完全相同。后续单集Escape包装与核心路由链修正不改变所拍Source/Person绘制，独立复核确认无需重拍；不把最终源哈希反向声称为拍摄当时哈希。所有图未改像素，照片占位如实显示缺少资源。

软件渲染／受控HTTP与媒体IO，未验证WindowsGPU、真实解码、原生多显示器输入或屏幕阅读器真机。不构建安装包、提交或推送。前轮历史事故处置仍为3精确恢复/23旧输出作废，本轮只核对已隔离后151文件未变，不宣称旧输出全部恢复。
