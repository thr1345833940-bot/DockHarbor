# DockHarbor 开发接续

## 当前基线

- 独立维护的 macOS 应用，SwiftPM，最低 macOS 15。源自 MIT 许可的 Eskele（基线 30da2c4），归属与第三方许可见 NOTICE.md、LICENSE、ThirdParty/。原 Eskele 项目独立保留。
- 当前开发分支 main。已完成 P1–P3 审核修复、分屏幕独立设置（物理屏与 Splits 虚拟屏）、跨屏窗口避让、点击与拖拽响应优化、`README.md` 与 `docs/` 六语言主页说明重构，以及本轮主线程解耦与渲染/启动面板专项性能优化；远端仓库为 `thr1345833940-bot/DockHarbor`（含 `docs/` GitHub Pages）。
- 六语言项目站点在 docs/，应用语言为英语、简体中文、繁体中文、日语、韩语、西语。

## 当前功能与取舍

- Dock 的固定入口与带标题的运行窗口分区，已隐藏的运行应用统一收进栏末尾的“已隐藏的应用”折叠菜单；支持原有中频文件夹（按标准路径精确识别，避免同名普通文件夹被误判）、全屏悬停显示和多屏策略。
- 分屏幕独立设置（`Model/DisplaySettings.swift`、`Services/ScreenMetrics.swift`、`Windowing/ScreenCoordinator.swift`、`UI/PreferencesView.swift`）：物理屏按硬件 UUID 持久化，Splits 虚拟屏（`vendorID = 0xEEEE`）按稳定名称键持久化（同名冲突回退 UUID），因此同时支持多物理屏与 Splits 虚拟分屏，且调整 Splits 比例或合并/拆分后自动恢复各自设置；逐屏支持独立覆盖显示/隐藏、停靠边缘、宽度模式、缩放比例、图标/标签样式、自动隐藏与仅本屏窗口过滤。
- 多屏工具栏局部刷新与低开销重绘（`Windowing/BarWindowController.swift`、`UI/BarContentView.swift`、`UI/ItemView.swift`、`Services/IconService.swift`）：按屏幕更新签名跳过未变更显示器，按布局签名区分焦点/角标等纯状态更新与布局变更（焦点切换不再重排或重设窗口 frame/z-order）；`ItemView` 全部绘制属性补齐 `!= oldValue` 变更检查、复用段落样式并缓存标签测高；`BarContentView` 对未变更复用项跳过重复图标查询且仅在子视图增删时调整 z-order；`IconService` 修复中频文件夹图标绕过缓存 `stat()` 并支持启动面板 48pt 图标后台预热。
- 跨屏应用窗口避让与主线程 AX 解耦（`Model/WindowClearance.swift`、`Services/WindowClearanceService.swift`、`Services/WindowService.swift`、`Services/WindowInfoService.swift`、`Services/FullScreenMonitor.swift`、`Services/SpaceWindowService.swift`、`Model/DockModel.swift`）：
  - `WindowClearanceService` 迁入独立串行后台队列，安全网轮询（4s）先用 `CGWindowList` 零跨进程 IPC 预筛与工具栏实际重叠的 PID，单窗口先判几何侵入再查 `isSettable`，写回前通过 `CGEventSource` 复核鼠标左键防拖拽竞态，并为超时/慢应用增加 15s 退避。
  - `WindowInfoService` 的 5s 安全网与事件刷新全部迁出 `@MainActor` 到独立串行队列，应用激活通知改为仅刷新前后两个应用（并与点击后刷新合并防抖），彻底隔离卡死第三方应用对主线程的影响；`SpaceWindowService` 的 3s 跨空间扫描同步迁至后台队列。
  - `FullScreenMonitor` 取消未触发的旧延迟任务、区分空间切换（0.4s/1.1s 重采样）与普通应用激活（40ms 防抖单查），并将 AX 查询迁至后台队列。
  - `WindowService.resolveOnActiveSpace` 命中目标 `duplicateIndex` 立即提前退出、遇超时直接短路不再回退爬菜单栏；`DockModel.press` 对 `.window` 按钮点击失败时直接回退激活应用，消除重复 `resolve()` 惩罚。
- 启动面板复用、文件夹叠层与拖拽修复（`Services/AppCatalog.swift`、`Model/LauncherContent.swift`、`UI/LauncherGridView.swift`、`UI/LauncherPanelController.swift`）：
  - `AppCatalogService` 仅在扫描结果真正变化时回调 `onChange` 并后台预热图标与拼音搜索索引（消除首开 48pt 图标解码与首次拼音搜索 ICU 冷启动卡顿）；打开面板不再强制 `maxAge: 0` 全盘重扫，且桌面态跳过 `All Apps` 分组计算。
  - `LauncherGridView` 按 UUID 签名复用桌面应用/文件夹视图，调整面板尺寸仅更新 frame（持久化推迟至 `windowDidEndLiveResize` / 关闭时），开关文件夹重挂复用原视图并在当前可见滚动位置弹出、返回桌面精确恢复原滚动位置。
  - 修复拖出文件夹时 `outsideArmed`（280ms）仅影响视觉而松手未校验的交互不一致问题。
- 本地固定签名由 Scripts/sign-local.sh 和 Scripts/build-app.sh 复用，Bundle ID 保持稳定；Scripts/sign-app.sh 已修复 macOS 默认 Bash 3.2 下空数组展开报错问题。不要重新生成签名身份或复制私钥入库。正式发行签名、公证、更新密钥需独立配置。

## 验证与安装

- 本轮完整 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test` 通过 **743 项**（704 应用、26 DockPrefsKit、13 TrashKit），新增覆盖：`WindowClearance` 几何侵入/PID 预筛、`BarContentView` 焦点变更局部重绘与免重排、`LauncherGridView` 跨缩放/开关文件夹视图复用与 `outsideArmed` 拖出确认、`DockModel.press` 失败免双调 `raiseWindow`、拼音索引预热匹配。
- `plutil -lint` 检查 `Resources/Info.plist` 及六语言 `.strings`/`.stringsdict` 全部 OK。
- 本轮已使用 Xcode 执行 `Scripts/build-app.sh release` 完成 Release 打包并通过固定签名 `codesign --verify --deep --strict` 校验（产出位于 `.build/out/Products/Release/DockHarbor.app`，尚未覆盖安装到本机 `~/Applications/DockHarbor.app`）。
- 尚待用户确认是否覆盖安装到 `~/Applications/DockHarbor.app` 并进行现场实测（Splits 三分屏重绘功耗、第三方应用卡顿隔离、窗口点击响应、启动面板首开与拖拽体验）。

## 接下来

1. 如用户确认体验新版本，将 `.build/out/Products/Release/DockHarbor.app` 覆盖安装至 `~/Applications/DockHarbor.app` 并通过 LaunchServices 重启后复核辅助功能权限与实机表现。
2. 如需推送至远端仓库，按用户明确指令再执行 `git push`。
3. 每次提交前继续同步更新本文件，并执行暂存区 `dev handoff check` 与 `dev scan`。
