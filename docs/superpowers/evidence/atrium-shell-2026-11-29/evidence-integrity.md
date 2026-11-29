# 历史临时取证副作用与处置

## 事实与影响

2026-11-29 顶部/窗口任务在额外运行旧 test/glass_surface_test.dart 时，旧测试未隔离输出路径，覆盖了26个 Git 忽略的历史临时PNG/JSON，位于 .superpowers/sdd/2026-11-26-style-spike/{pilot-1,glow-1}。这违反了本轮历史取证不可变的边界；发现后停止运行，并未将测试全绿当作历史完整性的证明。

源码、之前已验收的播放器/弹层改动、本轮新外壳 Before/After、旧原始 Before 和历史 Markdown 报告未受此覆盖影响。

## 用户决定与保全

用户通过结构化选项选择“保全并隔离，继续本轮”。Lead 在恢复前将全部26个发现时文件连同 SHA-256 保存在 .local/atrium-shell-evidence/incident/overwritten，并写入 manifest.json。保全副本哈希逐一验证一致。

3张 glow-1 亮色 After 图有可靠的字节级恢复依据：旧报告记载 Before=After 的 SHA-256，且未改动 Before 与该哈希一致。它们已从 Before 精确恢复，恢复后再次验证哈希。

其余23个被覆盖的旧原始输出没有找到已核验副本，不能宣称恢复。历史目录新增 EVIDENCE-INTEGRITY-2026-11-29.md 明确这些路径已失效，不能再用来证明原来的历史渲染或探针结果。没有把重新渲染伪装成原始恢复，也没有删掉保全现场。

## 防再次覆盖的修正

旧测试所有新 PNG/JSON/矩阵输出改为独立目录，默认 .local/test-evidence/glass-surface，可通过 GLASS_SURFACE_EVIDENCE_DIR 指定隔离目录。读取旧 Before 的函数与写入路径分离，只读不建目录。原13项像素/对比度断言保持。

独立复核发现任意 override 仍可能指回旧目录；这属于隔离修正的验收缺口，已交回补真实路径重叠/别名检查与行为测试。最终验收已使用真实解析器覆盖绝对／相对路径、点段、符号链接及父子目录重叠拒绝，5项保护与13项材质回归全部通过。Lead独立核对历史目录151个文件运行前后递归哈希0变化，所有新26个输出仅落在隔离目录；不是只检查源码字符串。全部29个改动Dart文件静态分析无问题，详见[verification.md](verification.md)。

此事故已作为独立范围处置，不以“无 Git diff”掩盖忽略文件的变化。该说明不宣称剩余23个旧原始文件已恢复。
