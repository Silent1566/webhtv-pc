# 真正悬浮 Dock 修正：有海报内容前后对照

用户截图指出上一版底部导航实际挤占整条96px区域，且材质偏厚。实际根因是AppShell缩小所有页面视口＋Dock使用致密染底。本轮改为全高页面、局部叠加半透明Dock，96px只加到各滚动区域末尾。

## 同一海报、同一滚动位置

实际Flutter AppShell＋DesktopWindowFrame，40条本地历史、8张已解码的**合成测试海报**，非外部影视素材。Before在生产修改前采集，After使用相同数据、主题、DPR1和固定滚动240px；last为各阶段最大滚动位置。未修改截图像素。

| 主题 / 尺寸 | 改动前普通滚动 | 改动后普通滚动 | 改动后末行 |
|---|---|---|---|
| 暗色1280×800 | [Before](before-grid-dark-1280x800-mid.png) | [After](after-grid-dark-1280x800-mid.png) | [末行](after-grid-dark-1280x800-last.png) |
| 亮色1280×800 | [Before](before-grid-light-1280x800-mid.png) | [After](after-grid-light-1280x800-mid.png) | [末行](after-grid-light-1280x800-last.png) |
| 暗色1024×640 | [Before](before-grid-dark-1024x640-mid.png) | [After](after-grid-dark-1024x640-mid.png) | [末行](after-grid-dark-1024x640-last.png) |
| 亮色1024×640 | [Before](before-grid-light-1024x640-mid.png) | [After](after-grid-light-1024x640-mid.png) | [末行](after-grid-light-1024x640-last.png) |

Before的海报在y704/544整条截断；After普通滚动时海报延伸到窗口底边，浮条两侧与下方均有实际内容经过，浮条只占自己范围的命中区。After滚到末尾才出现尾部避让，最后一排和分页按钮可移到菜单上方操作，不再整页留空。

## 半透明与可读性

- 面板染底：暗0.42／亮0.58，仍只一个有界模糊采样；不使用全宽底色条或逐项底板。
- [普通悬停/角标](after-contour-normal-hover-badge.png) ／ [2倍文字压力](after-contour-compact2x-hover-badge.png)。后者是480×320、DPR1、TextScaler2并横向滚到追剧项的实际截图；不要与对比探针的toImage2x光栅采样混淆。
- 白/黑海报区域上透明面与固定字色本身可能不满足对比；使用紧贴1px、零模糊字形轮廓保护图标/文字，不用全局加厚透明度解决。
- 实际背景贡献像素差为暗46.5/255、亮33.125/255；128段文字/图标运行的相邻轮廓采样最小对比暗9.232、亮4.818。此为有界光栅采样，不是所有壁纸或整个字形的通用WCAG认证；原墨色对面板不足的比值保留在日志，不伪称通过。

本目录18张实际原图与哈希源路径见captures.json。上一版空背景截图不足以发现占位问题，本轮不再用它们代表这项修正的视觉验收。

验证结果将记录于verification.md；界面为受控本地数据/媒体夹具的软件渲染，无WindowsGPU或真实解码声称。源码未提交或构建发行包。
