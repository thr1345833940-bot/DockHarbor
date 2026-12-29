# DockHarbor 开发接续

## 当前基线

- 独立维护的 macOS 应用，SwiftPM，最低 macOS 15。源自 MIT 许可的 Eskele（基线 30da2c4），归属与第三方许可见 NOTICE.md、LICENSE、ThirdParty/。原 Eskele 项目独立保留。
- 当前开发分支 main。已完成 P1–P3 审核修复、分屏幕独立设置（物理屏与 Splits 虚拟屏）、跨屏窗口避让、点击与拖拽响应优化，以及 `README.md` 与 `docs/` 六语言主页说明重构；按用户指令发布至 GitHub（`thr1345833940-bot/DockHarbor`）并启用 `docs/` GitHub Pages。
- 六语言项目站点在 docs/，应用语言为英语、简体中文、繁体中文、日语、韩语、西语。

## 当前功能与取舍

- Dock 的固定入口与带标题的运行窗口分区，已隐藏的运行应用统一收进栏末尾的“已隐藏的应用”折叠菜单；支持原有中频文件夹（按标准路径精确识别，避免同名普通文件夹被误判）、全屏悬停显示和多屏策略。
- 分屏幕独立设置（`Model/DisplaySettings.swift`、`Services/ScreenMetrics.swift`、`Windowing/ScreenCoordinator.swift`、`UI/PreferencesView.swift`）：物理屏按硬件 UUID 持久化，Splits 虚拟屏（`vendorID = 0xEEEE`）按稳定名称键持久化（同名冲突回退 UUID），因此同时支持多物理屏与 Splits 虚拟分屏，且调整 Splits 比例或合并/拆分后自动恢复各自设置；逐屏支持独立覆盖显示/隐藏、停靠边缘、宽度模式、缩放比例、图标/标签样式、自动隐藏与仅本屏窗口过滤。
- 跨屏应用窗口避让（`Model/WindowClearance.swift`、`Services/WindowClearanceService.swift`、`Services/WindowObserver.swift`）：默认开启 `keepWindowsClearOfBar`，基于辅助功能自动把侵入可见非自动隐藏显示栏的标准窗口收回工作区（含多屏与 Splits 全部虚拟分屏），跳过拖拽中、全屏、弹窗及跨屏横跨窗口，并具最小尺寸退避与菜单栏顶边保护；保留原有系统 Dock 停靠预留作为可选叠加。
- 启动面板的「桌面」自动加入所有已安装应用，用户可拖动排序、合并为 1×1 / 2×2 / 3×2 文件夹。通过 `LauncherCatalogIndex` 预建路径与 Bundle ID 索引，避免重排与搜索时的重复路径解析。新发现的应用追加到末尾，已有布局保留。
- 「所有应用」提供分类列表与搜索。桌面文件夹右键可改名、调整尺寸、删除文件夹（均按 ID 读取最新布局）；删除只把应用移回桌面，不卸载应用。空文件夹使用系统文件夹图标，预览与中频文件夹图标按 Retina 清晰度绘制。
- 拖拽与点击响应已优化：`WindowService.resolve` 为当前桌面窗口增加快速路径（普通点击不再遍历目标应用整个菜单栏），点击后异步刷新窗口信息；`IconService` 改用轻量缓存 `stat` 避免每次重绘大量 `attributesOfItem`；启动面板网格拖拽支持间隙与行尾自动吸附、以垂直插入线区分排序与合并，并修复文件夹内原位拖拽瞬移问题；打开面板、切换标签、右键打开文件夹与返回桌面均同步重置滚动位置。
- 本地固定签名由 Scripts/sign-local.sh 和 Scripts/build-app.sh 复用，Bundle ID 保持稳定；Scripts/sign-app.sh 已修复 macOS 默认 Bash 3.2 下空数组展开报错问题。不要重新生成签名身份或复制私钥入库。正式发行签名、公证、更新密钥需独立配置。

## 验证与安装

- 最近完整 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test` 通过 736 项（697 应用、26 DockPrefsKit、13 TrashKit），覆盖布局、文件夹与网格间隙拖拽、多屏分隔线、分屏配置合并/回写与跨屏窗口避让几何等逻辑。
- `plutil -lint` 检查 Info.plist、entitlements 及六语言 `.strings`/`.stringsdict` 全部通过；六语言键一致性检查通过；已补齐设置页漏本地化文案、对齐隐藏应用与角标说明、并系统校对繁体中文术语（Finder / 垃圾桶 / 項目 / 快速鍵 / 權限等）。
- Release 使用 Xcode 构建并通过严格签名校验，已覆盖安装到本机 `~/Applications/DockHarbor.app` 并通过 LaunchServices 启动（复用固定签名与 designated requirement）。
- 尚待用户现场确认辅助功能权限是否保留、Splits 三分屏下的分屏独立设置与窗口避让效果、点击响应速度、桌面与文件夹拖拽排序及面板滚动。

## 接下来

1. 根据现场体验持续优化 Splits 多分屏与启动面板交互细节；如有改动，先跑 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test` 与 Release 打包校验再覆盖本地 `~/Applications/DockHarbor.app`。
2. 正式发行签名、公证 DMG 与 Sparkle 自动更新密钥仍保持在仓库外按需独立配置。
3. 每次提交前继续同步更新本文件，并执行暂存区 `dev handoff check` 与 `dev scan`。
