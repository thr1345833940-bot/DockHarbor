# DockHarbor 开发接续

## 当前基线

- 独立维护的 macOS 应用，SwiftPM，最低 macOS 15。源自 MIT 许可的 Eskele（基线 30da2c4），归属与第三方许可见 NOTICE.md、LICENSE、ThirdParty/。原 Eskele 项目独立保留。
- 当前开发分支 main。最近功能基线为 4cba487，包含桌面自动收集和文件夹改进。接手时先运行 `git status --short`、`git branch --show-current`、`git log -5 --oneline`，检查正在运行的应用和其他任务。
- 尚未配置远端或公开发布。用户要求先审核，未经明确授权不要创建公开仓库、推送或发布。六语言项目站点在 docs/，应用语言为英语、简体中文、繁体中文、日语、韩语、西语。

## 当前功能与取舍

- Dock 的固定入口与带标题的运行窗口分区，支持隐藏运行应用、原有中频文件夹、全屏悬停显示和多屏策略。
- 启动面板的「桌面」自动加入所有已安装应用，用户可拖动排序、合并为 1×1 / 2×2 / 3×2 文件夹。动态列数布局，排序与文件夹保存在独立布局 JSON。新发现的应用追加到末尾，已有布局保留。
- 「所有应用」提供分类列表与搜索。桌面文件夹右键可改名、调整尺寸、删除文件夹；删除只把应用移回桌面，不卸载应用。空文件夹使用系统文件夹图标。
- 应用扫描、图标和布局分别见 Sources/DockHarbor/Services/、Model/LauncherLayout.swift；面板和网格见 UI/LauncherPanelController.swift、UI/LauncherGridView.swift。中频文件夹与桌面文件夹并存。
- 本地固定签名由 Scripts/sign-local.sh 和 Scripts/build-app.sh 复用，Bundle ID 保持稳定。不要重新生成签名身份或复制私钥入库。正式发行签名、公证、更新密钥需独立配置。

## 验证与安装

- 最近完整 `make test` 通过 718 项（679 应用、26 DockPrefsKit、13 TrashKit），覆盖布局保留与去重等逻辑。六语言资源一致性检查通过。
- Release 使用 Xcode 构建，严格签名验证通过。已覆盖本机 `~/Applications/DockHarbor.app` 并启动，复用固定签名。旧版保留在本机临时安装备份中。
- 尚待用户实际确认辅助功能权限是否保留、桌面是否完整显示、拖拽与删除文件夹、面板滚动及首行是否裁切。多屏、全屏和隐藏系统 Dock 的交互验收仍需现场验证。自动测试不能替代这些检查。
- 历史站点检查覆盖六语言、窄屏和宽屏的链接与布局。繁体中文仍欢迎母语审校。公开签名、公证 DMG 和自动更新尚未配置。

## 接下来

1. 从项目根目录执行 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test` 复核当前工作树。
2. 根据用户现场反馈检查桌面布局、文件夹右键与权限。需要本地试装时执行 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer Scripts/build-app.sh release`，退出旧版后覆盖同一安装路径，核对签名和实际权限。不要无故重置系统授权。
3. 预览网站可执行 `make docs`。公开发布需用户明确批准后再处理远端与 Pages。
4. 每次提交同步更新本文件，并按 AGENTS.md 运行暂存区 handoff check 和 scan。私人路径、签名凭证与原始日志留在仓库外。
