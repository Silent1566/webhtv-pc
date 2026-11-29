# 浏览详情共享底部导航 — 实际界面对照

本轮让站源影片详情、纯TMDB详情、人物页和单集详情在有效主导航会话中使用同一组选中项／追剧角标，并可按已有双层感应区唤出。详情保留自己的原生AppBar和返回，不复制主页面配置顶栏。播放器、确认框和图片查看器不接入主导航层。

## 四组同场景Before／After

| 页面／主题 | Before | 唤出后 |
|---|---|---|
| 站源详情暗色 | [Before](before-source-dark-1280x800.png) | [After](after-source-dark-1280x800.png) |
| 站源详情亮色 | [Before](before-source-light-1280x800.png) | [After](after-source-light-1280x800.png) |
| 人物页暗色 | [Before](before-person-dark-1280x800.png) | [After](after-person-dark-1280x800.png) |
| 人物页亮色 | [Before](before-person-light-1280x800.png) | [After](after-person-light-1280x800.png) |

以上实际Flutter AppShell＋DesktopWindowFrame＋原生MaterialPageRoute，1280×800／DPR1；确定性本地数据、NotoCJK／Roboto／MaterialIcons真字体，照片缺失位置如实显示占位，不声称外部影片或肖像素材。Before在接入生产修改前采集，未重构旧页面、未修改图片像素。

## 隐藏与末尾避让

- [站源暗色隐藏](after-source-dark-hidden-1280x800.png)
- [人物暗色隐藏](after-person-dark-hidden-1280x800.png)
- [1024×640站源详情末尾](after-source-dark-compact-tail-1024x640.png)

两种暗色隐藏图均与对应Before**字节完全相同**：原页头、背景、首屏位置未被改动。唤出时只叠加一条底部浮条；主滚动内容末尾按有效绑定增加96px，最后操作可以滚到浮条上方，而非缩小页面视口。原ShellDock／AutoHide／Insets三个基础文件与本轮开始快照字节一致。

本目录11张截图源路径与SHA-256见captures.json。它们验证站源／人物可见布局；纯TMDB、单集、原生弹层遮挡和实际PlayerPage隔离由真实widget/路由交互测试补充，不假称这11图覆盖所有状态。

## 主导航跳转规则

从详情点击任一底部目的地（包括当前主页面）先退到绑定的准确主路由，再执行原切换逻辑；不是只修改被详情遮住的底层。嵌套Navigator的单集根路由也按原生拥有者链安全返回，不能误退到isFirst。普通返回仍退一层。主动退出清除旧详情，已发HTTP迟到结果或尚未发请求的父详情恢复都不会重新带回旧页。

弹层打开时原路由浮条允许在遮罩下保持挂载状态，但不能接收点击、Tab焦点或缓存导航回调；播放器页无可见主导航。原生遮罩位于上层，未使用覆盖整个Navigator的全局导航图层。

独立验证与最终测试统计见verification.md。使用受控数据/媒体IO的软件渲染，不代表WindowsGPU或成功真实解码验证。未构建安装包、提交或推送。设置页宽度建议未在本轮实施。
