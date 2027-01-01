# DockHarbor 开发接续

## 当前基线

- **v0.1.1 候选（2027-01-01）**：完成退出与恢复可靠性 R1–R9。统一正常退出状态与独立 POSIX 信号队列，在 AppKit 主 RunLoop（包括 modalPanel、eventTracking）投递一次性回复；冻结 Dock apply/watchdog 和工具箱新启动，先撤销输入拦截再恢复，正常停机保留 CLI/PTY 清理。3 秒记录所处阶段，5 秒或二次信号时以非零状态紧急退出，跳过可能阻塞的 atexit。强退若发生在恢复之前，原始 dirty 备份与已有 CLI 租约保留待恢复。
- DockPrefsKit 的备份读写、偏好同步与 Dock 重启请求均显式报告失败；仅确认备份缺失或已完成恢复时开始新备份，写入成功才允许抑制，恢复同步及重启请求成功后才标 clean。损坏的备份保留，失败可重试。GUI 与离线救援持有同一支持目录的排他文件锁，兼容旧版注册的运行实例检查。`make stop` 向已注册的 GUI 实例请求退出并等待 PID 消失，失败时中止 `make run`；`make restore-dock` 对已恢复/无备份幂等，`make reset-dock` 明确重置可见性及时间参数、保留原备份。
- 退出修复基线：使用完整 Xcode 运行 `make test`，866 项通过（DockHarbor 793、HarborToolboxKit 28、DockPrefsKit 31、TrashKit 14）；退出集成测试 7 项含 12 个场景，实际启动独立 AppKit 调试进程并发送三种信号，验证主队列/Timer 退出、真实 CLI/PTY 子进程回收、modalPanel、二次信号、失去回复及主线程阻塞时五秒超时、跨进程锁及复位。隔离 Dock 偏好为内存，备份与租约位于临时目录，故障注入涵盖写失败、损坏、同步失败、clean 标记失败、重启请求失败。六语言资源及 Info.plist lint 通过，Release 编译通过。
- 回归测试（2027-01-01）：补充窗口扫描与焦点、底栏重排、启动器拖拽与布局持久化、卸载分批处理、输入拦截与子进程重启等行为测试。通过可注入的系统调用、时钟与调度器复测边界条件。`make test` 默认使用 `--no-parallel`，与 CI 一致。
- 最新验证：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test` 共 885 项，884 通过、1 跳过、0 失败，含退出集成测试。会临时改动系统登录项的实机探针默认跳过（`DOCKHARBOR_LOGIN_ITEM_PROBE` 未启用）。
- 待验：以固定签名身份生成候选包（版本 0.1.1，下一构建号 20），经用户允许后在实际安装路径验收原生 Dock 七键、真实 CGEventTap、状态菜单/右键菜单、Apple Event、升级迁移及退出后活动进程；本轮未覆盖安装，未执行实际原生 Dock 恢复或卸载。异构审查阈值已到，待用户允许对外同步候选快照后按约定完成。下一步命令 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer DOCKHARBOR_VERSION=0.1.1 DOCKHARBOR_BUILD=20 DOCKHARBOR_REQUIRE_INTENTS=1 Scripts/build-app.sh release`。

- 首个里程碑 v0.1.0（2026-12-31，build 19）：功能范围见 `CHANGELOG.md`，工具箱用法见 `TOOLBOX.md`。以完整 Xcode 执行两次 `DOCKHARBOR_VERSION=0.1.0 DOCKHARBOR_BUILD=19 DOCKHARBOR_REQUIRE_INTENTS=1 Scripts/build-app.sh release`，去除调试路径后用固定本地身份重新签名；代码与资源一致。arm64 DMG 已通过校验、只读挂载及应用严格签名验证，未覆盖安装。此包仅供本机，未用 Developer ID 签名或公证；如需公开发行，配置发行身份和公证凭证后按同版本和构建号运行 `make package`。

- 独立维护的 macOS 应用，SwiftPM，最低 macOS 15。源自 MIT 许可的 Eskele（基线 30da2c4），归属与第三方许可见 NOTICE.md、LICENSE、ThirdParty/。原 Eskele 项目独立保留。
- 当前开发分支 main。已完成 P1–P3 审核修复、分屏幕独立设置（物理屏与 Splits 虚拟屏）、跨屏窗口避让、点击与拖拽响应优化、`README.md` 与 `docs/` 六语言主页说明重构、主线程解耦与渲染/启动面板专项性能优化，以及内置应用卸载与残留清理模块；远端仓库为 `thr1345833940-bot/DockHarbor`（含 `docs/` GitHub Pages）。
- 六语言项目站点在 docs/，应用语言为英语、简体中文、繁体中文、日语、韩语、西语。四页签共用四张英文真机 WebP 截图；`node --check docs/assets/demo.js` 和六语言页面 1440 / 390 像素宽度下的切换、方向键、放大及 Esc 检查通过。运行 `make docs` 可在本地复验，发布后还需核对 Pages 静态资源。

## 当前功能与取舍

- Dock 的固定入口与带标题的运行窗口分区，采用非活跃轻底 / 悬停 / 前台磨砂亮卡三层状态层级；已隐藏的运行应用统一收进栏末尾的 2×2 磨砂“已隐藏的应用”抽屉（支持独立宫格浮层、悬停快捷退出、全部显示，以及与废纸篓在最右侧拖拽换位）；旧中频应用已通过 Layout v2 一次性迁移完成退场并清理专用分组/图标/菜单遗留代码（保留磁盘文件与用户后续手动固定能力）；支持全屏悬停显示和多屏策略。
- 分屏幕独立设置（`Model/DisplaySettings.swift`、`Services/ScreenMetrics.swift`、`Windowing/ScreenCoordinator.swift`、`UI/PreferencesView.swift`）：物理屏按硬件 UUID 持久化，Splits 虚拟屏（`vendorID = 0xEEEE`）按稳定名称键持久化（同名冲突回退 UUID），因此同时支持多物理屏与 Splits 虚拟分屏，且调整 Splits 比例或合并/拆分后自动恢复各自设置；逐屏支持独立覆盖显示/隐藏、停靠边缘、宽度模式、缩放比例、图标/标签样式、自动隐藏与仅本屏窗口过滤。
- 多屏工具栏局部刷新与低开销重绘（`Windowing/BarWindowController.swift`、`UI/BarContentView.swift`、`UI/ItemView.swift`、`Services/IconService.swift`）：按屏幕更新签名跳过未变更显示器，按布局签名区分焦点/角标等纯状态更新与布局变更（焦点切换不再重排或重设窗口 frame/z-order）；`ItemView` 全部绘制属性补齐 `!= oldValue` 变更检查、复用段落样式并缓存标签测高；`BarContentView` 对未变更复用项跳过重复图标查询且仅在子视图增删时调整 z-order；`IconService` 修复中频文件夹图标绕过缓存 `stat()` 并支持启动面板 48pt 图标后台预热。
- 跨屏应用窗口避让与主线程 AX 解耦（`Model/WindowClearance.swift`、`Services/WindowClearanceService.swift`、`Services/WindowService.swift`、`Services/WindowInfoService.swift`、`Services/FullScreenMonitor.swift`、`Services/SpaceWindowService.swift`、`Model/DockModel.swift`）：
  - `WindowClearanceService` 迁入独立串行后台队列，安全网轮询（1.5s）先用 `CGWindowList` 零跨进程 IPC 预筛与工具栏实际重叠的 PID，单窗口先判几何侵入再查 `isSettable`，后台避让使用独立 0.5s AX 超时（兼容 Chromium/Electron/WebKit 同步重排耗时），写回前临时关闭 `AXEnhancedUserInterface` 并在结束时恢复、兼容无 `AXStandardWindow` 子角色的无边框主窗口、先缩尺寸再移位并在调整后 0.35s 复检防缩放动画回弹、收紧上下双屏跨屏判定阈值避免轻微越界漏避让，同时响应应用激活与空间切换事件。
  - `WindowInfoService` 的 5s 安全网与事件刷新全部迁出 `@MainActor` 到独立串行队列，应用激活通知改为仅刷新前后两个应用（并与点击后刷新合并防抖），彻底隔离卡死第三方应用对主线程的影响；`SpaceWindowService` 的 3s 跨空间扫描同步迁至后台队列。
  - `FullScreenMonitor` 取消未触发的旧延迟任务、区分空间切换（0.4s/1.1s 重采样）与普通应用激活（40ms 防抖单查），并将 AX 查询迁至后台队列。
  - `WindowService.resolveOnActiveSpace` 命中目标 `duplicateIndex` 立即提前退出、遇超时直接短路不再回退爬菜单栏；`DockModel.press` 对 `.window` 按钮点击失败时直接回退激活应用，消除重复 `resolve()` 惩罚。
- 启动面板复用、文件夹叠层与拖拽修复（`Services/AppCatalog.swift`、`Model/LauncherContent.swift`、`UI/LauncherGridView.swift`、`UI/LauncherPanelController.swift`）：
  - `AppCatalog` 改为仅排除无界面纯后台进程（`LSBackgroundOnly`），保留 `LSUIElement` 菜单栏/工具类应用（如 Splits、Telas、Zones、Snipaste、Google Drive、截屏等），使其正常进入「所有应用」与启动面板桌面；`AppCatalogService` 仅在扫描结果真正变化时回调 `onChange` 并后台预热图标与拼音搜索索引（消除首开 48pt 图标解码与首次拼音搜索 ICU 冷启动卡顿）；打开面板不再强制 `maxAge: 0` 全盘重扫，且桌面态跳过 `All Apps` 分组计算。
  - `LauncherGridView` 按 UUID 签名复用桌面应用/文件夹视图，调整面板尺寸仅更新 frame（持久化推迟至 `windowDidEndLiveResize` / 关闭时），开关文件夹重挂复用原视图并在当前可见滚动位置弹出、返回桌面精确恢复原滚动位置；文件夹拖拽预览图改为 56×56 完整九宫格缩略图。
  - 修复拖出文件夹时 `outsideArmed`（280ms）仅影响视觉而松手未校验的交互不一致问题，且一旦触发 `outsideArmed` 即锁定为桌面投放态并彻底隐藏展开叠层，拖拽回文件夹右侧或原展开覆盖区时不再弹回文件夹；关闭 `NSTableView.floatsGroupRows` 并在切回桌面时先清空表数据与内容缩进，彻底消除从「所有应用」切回「桌面」时顶部残留「最近安装」浮动标题条。
  - 启动面板桌面顶部新增独立筛选栏（`全部` / `个人收藏` / `最近使用的应用` 胶囊切换），以桌面图标网格形式筛选应用（含文件夹内的应用、筛选态禁用误拖重排、支持右键菜单与点击启动）；从右上角「更多选项」菜单中移除「所有应用 / 个人收藏 / 最近使用的应用」三项，并将该 `ellipsis.circle` 图标放大至 19pt 提升可点性。
  - 修复桌面文件夹（含 `2×2`、`3×2` 与 `1×1`）拖拽胡乱跳动及最右侧槽位无法到达问题：`LauncherGridLayout.bestInsertion` 以单趟 $O(N)$ 增量模拟全部插入位并按网格中心距（行距加权）选择最贴合指针的真实落点，`LauncherGridView` 直接以完整 `w×h` 槽位框所见即所得预览落点、拖拽时柔和淡化原卡片并支持从文件夹卡片空白处起拖，通过 `Drop.exactBefore` 精确传入 `reorder`（含追加到末尾）确保松手位置与预览 100% 一致。
- 内置应用卸载与残留清理（`Services/AppUninstallerService.swift`、`UI/UninstallSheetController.swift`、`TrashKit/Trash.swift`、`Services/AppCatalog.swift`、`UI/LauncherPanelController.swift`、`App/AppDelegate.swift`）：
  - 参考专业清理工具（AppCleaner / Pearcleaner）安全规范自研扫描与卸载流程：读取目标 `.app` 的 Bundle ID 与内置 `PlugIns` / `LoginItems` / `XPCServices` / `Helpers` 子标识，扫描 `~/Library` 下 13 类关联位置（应用支持、偏好设置含 `ByHost`、缓存、容器、共享容器、已保存状态、WebKit、HTTP 存储、日志、Cookies、启动代理、应用脚本、崩溃报告）。
  - 安全保护：通用词与过短名称不做裸名匹配；非 Apple 应用排除 `com.apple.*`；排除 DockHarbor 自身；符号链接防越界；`Group Containers` 默认**取消勾选**防误删共享数据；全部删除走三级安全废纸篓管线（`FileManager.trashItem` → `NSWorkspace.recycle` → 通过类型化 AppleEvent 参数调用 Finder `delete (POSIX file ... as alias)`，修复直接发 `typeFileURL` 触发 `-1708` 的问题，触发原生 Touch ID / 管理员授权以支持 Mac App Store 与 `root:wheel` 应用，保留“放回原处”），且遵循先移 `.app` 本体再清残留的原子顺序，失败或用户取消授权时不误删关联数据；失败弹窗提供一键「在 Finder 中显示」。
  - 原生 AppKit 预览弹窗支持异步扫描与体积统计、全选/取消全选、双击或按钮在 Finder 中定位、运行中应用提示并支持「退出并移到废纸篓」；同时接入启动面板右键菜单（`卸载…`，保留第三方清理工具联动）与主栏 `.app` 的 `选项 -> 卸载…`。卸载 `.app` 本体后立即调用 `AppCatalogService.forget(url:)` 并同步移除桌面图标，跳过 15 秒更新宽限期。
- 本地固定签名由 Scripts/sign-local.sh 和 Scripts/build-app.sh 复用，Bundle ID 保持稳定；Scripts/sign-app.sh 已修复 macOS 默认 Bash 3.2 下空数组展开报错问题。不要重新生成签名身份或复制私钥入库。正式发行签名、公证、更新密钥需独立配置。

## 验证与安装

- v0.1.0（2026-12-31）：修正启动器和隐藏抽屉在滚动、切页及关闭时的悬停残留，调整应用与窗口菜单，同步六语言固定操作文案。使用完整 Xcode 运行 `make test`，853/853 通过（DockHarbor 786、HarborToolboxKit 27、DockPrefsKit 26、TrashKit 14），含悬停互斥和滚动回归；Info.plist 和 12 份本地化文件均通过 `plutil -lint`。复验使用 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test`，单独的 Command Line Tools 缺少 TestingMacros。

- 本轮完整 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test` 一次性通过 **753 项**（713 应用 + 26 DockPrefsKit + 14 TrashKit），新增覆盖文件夹拖出锁定投放态、桌面筛选栏（收藏/最近使用复用原图标 ID 与去重保序）以及六语言新增 `"All"` 词条一致性校验。
- 已通过 `Scripts/build-app.sh release` 完成 Release 打包与固定签名严格校验，并覆盖安装至 `~/Applications/DockHarbor.app` 通过 LaunchServices 重启运行。
- 尚待用户现场复核桌面多格文件夹拖拽到最右侧/跨行落点的实际手感，以及 Mac App Store 应用移入废纸篓的表现。

## 接下来

1. 根据现场反馈继续细化清理规则与启动面板交互；本地改动通过测试后默认直接打包 Release 并覆盖更新重启 `~/Applications/DockHarbor.app`（无需反复询问确认）。
2. 如需推送至远端仓库，按用户明确指令再执行 `git push`。
3. 每次提交前继续同步更新本文件，并执行暂存区 `dev handoff check` 与 `dev scan`。

## 性能与卸载安全复审修复

- 在当前 main 工作区的既有未提交改动上继续修复。卸载扫描结合已安装应用目录排除更精确命中其他应用的项目及同 Bundle ID 的其他安装副本。裸名称、非精确前缀和共享容器默认取消勾选并提示复核，精确 Bundle ID 和有效 ByHost UUID 匹配可默认勾选。
- 确认卸载时冻结选择，等待应用退出可取消，执行期间锁定复选框及独立窗口关闭。退出后重新检查目标应用身份，废纸篓回退遇到用户取消不再继续请求 Finder 删除。
- 窗口避让后台任务使用带锁的配置代数，关闭、屏幕/栏配置变化和停止时使旧请求失效，逐次 AX 几何写入前校验代数与拖动状态。常驻 1.5s 检查直接读取 RunningAppsService 缓存的可见普通应用 PID。
- AXObserver 与注册操作迁移至独立 RunLoop 线程，事件回传主线程。窗口扫描对激活切换、显示器或运行应用集合变化产生的过期结果重新调度，保留周期性安全扫描。
- 中频文件夹操作主动刷新栏图标，应用图标缓存增加版本与更新检测，启动面板签名关联版本；显式卸载令在途应用扫描失效，避免旧结果重新添加桌面图标。
- 验证：完整 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test` 通过 756 项（716 应用、26 DockPrefsKit、14 TrashKit），包含同系应用排除与保守默认选择、卸载扫描过期快照及图标版本回归；六语言资源和 Info.plist、entitlements lint 通过。Release 用固定签名打包并覆盖本机安装，经 LaunchServices 启动。designated requirement 与安装前一致，`--diagnose` 实际返回辅助功能 granted。运行采样确认专用 AX RunLoop 已启动。另一次 15 秒采样中 CPU 瞬时值 0–8.5%，前段多数低于 2%，物理 footprint 约 53.3 MB（新启动后短时样本，未与此前长时间运行状态做等条件比较）。
- 待现场确认：实际 Finder 授权与取消、卸载预览交互、Splits 快速切换和拖动期间的窗口避让、长时间运行及多屏性能。未实际卸载任何本机应用。保留既有未提交改动，等待统一确认后提交及发布。

## 同应用多窗口身份与自动合并

- 在原有未提交工作区之上继续开发。WindowIdentityTable 按进程维护不复用的会话窗口编号，以可选的动态 CGWindowID 和公开 AX 元素判等关联真实窗口。焦点通过 AXFocusedWindow 元素或窗口号判断；标题变化与 Z-order 变化不再改变任务身份。关闭通知和退出通知令旧引用失效；还可访问的跨 Space 窗口暂时离开列表时保留其身份。
- 窗口按钮、原生选择菜单、最小化/恢复、关闭、滚轮切换和预览使用稳定引用。遇到歧义或旧目标失效时保守退出。同名编号用于标题与悬停，标题截断时增加小型编号提示。预览优先按 PID 和 CGWindowID 精确匹配，无窗口号时只在标题和几何位置唯一匹配的情况下显示。
- BarContentView 依据各显示器的实际可用长度、行数和原有布局求解器计算是否还有标签空间，必要时将同一进程的窗口合并为带数量的任务图标，单击打开原生窗口选择菜单，恢复足够空间后重新展开。保留全局源列表以维持原有排序、拖拽索引和逐屏过滤。
- 验证：完整 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test` 通过 765 项（725 应用、26 DockPrefsKit、14 TrashKit），新增 9 项覆盖同名窗口、编号与焦点顺序变化、失效及复用窗口号、公开 AX 兜底、跨 Space 返回、不同宽度和显示器、预览歧义与最小化决策。Release 固定签名构建，六语言资源 lint 通过。使用新构建的只读 `--diagnose-windows` 经 LaunchServices 检查本机真实窗口，ChatGPT 的两个同名窗口得到两个不同会话 ID、两个不同 CGWindowID、两个编号且恰有一个焦点标记。
- 待现场确认：鼠标连续切换/最小化实际手感、真实跨 Space 窗口、截图预览及 Splits 屏幕伸缩时的菜单和布局。未主动切换、最小化或关闭用户正在使用的窗口。按本轮授权保留运行中的本地版本及系统 Dock 状态，未覆盖安装、变更权限、提交或推送。

## 启动器边界及输入法层级修复

- LauncherPanelGeometry 先从可见屏幕扣除实际停靠栏完整边界和间距，锚定和居中均在剩余区域内钳制宽高，极小屏幕优先遵守安全区。点击和快捷键均传入栏最终显示 frame；面板尺寸约束随安全区更新。
- 启动器打开时按 appsMenuSource 初始化桌面筛选及列表来源，占位文案跟随当前筛选。保留原有全局搜索查询路径。
- 新默认 fullScreenBehavior 为 revealOnHover，已有显式 show/hide/revealOnHover 配置正常解码。
- 普通栏使用 floating 层级，只有实际系统 Dock 停放预留模式（suppressSystemDock 与有效 reserveSpace 同时成立）提升至 Dock 层级加一。普通模式不再执行重压置顶；停放模式仅响应实际 Dock 重启、屏幕唤醒、Space 或屏幕配置变化。保留正常悬停滑出行为。
- 验证：使用 Xcode 执行 swift build 与 swift test 均通过，769 项测试（729 应用、26 DockPrefsKit、14 TrashKit）。新增底栏、左右侧栏、居中和短屏幕几何及层级测试，扩展全屏设置解码断言。测试编译有两处与上一轮相同的已有警告，无新增警告。
- 待实机验证：大尺寸启动器和多行栏、左右侧栏及居中、默认收藏/最近应用、全屏悬停、中文输入法候选窗口、系统 Dock 预留模式。未覆盖安装、推送或提交，保留前序多窗口与其他未提交改动。

## 设置窗口重构与本地化

- 固定 700 × 560 pt 设置窗口，190 pt 左侧导航和独立滚动的 grouped Form 内容，六页为外观与布局、栏内容、窗口与交互、显示器与全屏、启动器、通用与系统。按原页面逐项核对，50 个直接 Settings 字段绑定全部保留，手动写入和 PreferencesActions 调用亦保留。
- 栏高度与厚度微调并列，按钮宽度、自动隐藏延时采用滑块与独立数值。长说明放入标题旁的帮助弹窗，保留必要的权限和覆盖状态提示。逐屏支持查看覆盖状态与重置全局。
- 启动器页复用 LauncherPanelController 的居中设置、扫描目录与桌面布局读写，文件选择和导入确认可从设置窗口呈现。保留原启动器菜单入口，二者使用同一持久化逻辑。通用页包含配置目录及折叠的高级图标、角标、进度配置。
- 六语言 Localizable.strings 各 533 个键，集合相同，英文目录无孤立或缺失键；修正简体中文术语，补充权限描述及其实际本地化。
- 验证：使用既定 Xcode 工具链 swift build 成功，无新增警告；swift test 769 项通过（729 应用、26 DockPrefsKit、14 TrashKit），保留原有两项测试编译警告。实机设置窗口视觉、导航、快捷键录制与启动器文件选择交互待确认。未覆盖安装、提交或发布。

## 单窗口点击置顶与全屏层级修复

- 修复单窗口应用/窗口按钮（如 Ghostty、O+互联）点击无反应或不置顶：`WindowService.raise(_:pid:)` 先对已隐藏应用执行 `unhide()`、取消最小化并尝试 `kAXRaiseAction`（不再因非标准窗口返回 `actionUnsupported` 而中断），随后通过 `NSApp.yieldActivation(to:)` + 单实例 `NSWorkspace.shared.openApplication(activates: true)` 绕过 macOS 14+ 后台 Agent 协作激活拦截，并在激活回调后补一次目标窗口 `kAXRaiseAction` 保持多窗口顺序；`DockModel.press(_:)` 与 `activate(_:)` 在 `.window` 按钮的 `toggleWindow` / `raiseWindow` 返回 `false` 且进程仍存活时回退调用 `bringForward(ref, copy:)`，不再静默吞掉点击。
- 修复全屏与输入法候选框/全屏弹层互相侵占：`BarPanel.level(coveringParkedDock:isFullScreen:)` 与 `BarWindowController` 在 `isFullScreen == true` 时强制将该屏栏层级降至 `.floating` 并禁止 `reassertWindowOrder()` 在全屏下重压置顶；`WindowService.focusedWindowFullScreenOffMain` 使用独立 `0.4s` 后台 AX 超时，在 `AXFocusedWindow` 缺失/滞后或焦点落在浮层时回退检查 `AXWindows` 中任意全屏窗口并支持按窗口中心兜底屏幕归属；`FullScreenMonitor` 将空间切换重采样扩展为 `[0.35, 0.9, 1.6]` 并在退出全屏判定为 `false` 时立即清除对应屏幕的全屏标记。
- 验证：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build` 零警告通过，`swift test` 全部 **769 项**通过（729 应用 + 26 DockPrefsKit + 14 TrashKit），包含全屏降级 `.floating` 回归测试。已通过 `Scripts/build-app.sh release` 完成 Release 打包与持久化本地身份签名，严格校验 `codesign --verify --deep --strict` 通过且 designated requirement 保持一致，覆盖安装至 `~/Applications/DockHarbor.app` 并经 LaunchServices 重启运行。待用户现场复核 Ghostty / O+互联 点击置顶与全屏/中文输入法表现。

## 审核单剩余项收口（设置页 Sheet + 外部命令看门狗 + 卸载器 Finder 激活）

- 修复设置页启动器面板文件选择与导入/导出按钮依赖 `NSApp.keyWindow` 偶发无响应：`PreferencesWindowController` 将显式设置窗口句柄通过 `windowProvider` 透传至 `PreferencesTabController` 与 `LauncherPreferencesPane`，`LauncherPanelController` 的 `addScanFolder`、`exportDesktop`、`importDesktop` 与 `present(_:parent:)` 在无可见宿主窗口时自动回退至 `runModal()`，彻底消除点击被静默吞掉。
- 修复 `BadgeService` 与 `ProgressService` 外部 shell/osascript 命令超时可能阻塞线程与锁死 `inFlight`：新增 `Services/SubprocessRunner.swift`，使用 `posix_spawn` + `POSIX_SPAWN_SETPGROUP` 为子进程创建独立进程组，并通过非阻塞 `poll()` + 输出上限读取 stdout，超时后主动关闭读端并向整个进程组 `-pid` 依次发送 `SIGTERM`（150ms 宽限）与 `SIGKILL` 再 `waitpid` 回收，彻底消除忽略 `SIGTERM` 或孙进程继承 stdout 导致的永久阻塞。
- 修复 `AppUninstallerService` Tier-3 调用 Finder 删除前使用裸 `activate()` 的问题：改为 `NSWorkspace.shared.openApplication(activates: true)` 唤起 Finder，避免 macOS 14+ 后台代理下管理员授权/Touch ID 弹窗被压在后台。
- 对齐 `PreferencesView` 两处细节：`BehaviourPane.reservationLimitation` 改为基于主菜单栏显示器有效覆盖配置计算；`GeneralPane` 的「高级配置」折叠组页脚补充说明 `badges.json` 与 `progress.json` 来源配置并同步 6 语言本地化（每语种 534 条 key，`plutil -lint` 与 `LocalizationTests` 全通过）。
- 验证：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build` 零警告通过，`swift test` 全部 **771 项**通过（731 应用 + 26 DockPrefsKit + 14 TrashKit），新增 `SubprocessRunnerTests` 覆盖正常输出、非零退出及 `trap '' TERM` + 孙进程继承 stdout 的超时强杀回归。已完成 Release 持久化本地签名构建、`codesign --verify --deep --strict` 校验并覆盖安装重启 `~/Applications/DockHarbor.app`（designated requirement 一致，辅助功能权限保持 `granted`），同时已将本机 `settings.json` 的 `fullScreenBehavior` 切换为 `revealOnHover`。待现场确认后统一执行暂存区检查与提交。

## 启动器桌面阶段 1 改造（三档位文件夹 + 2D 显式坐标与局部挤推求解器）

- 文件夹三档位模型（`Model/LauncherLayout.swift`、`UI/LauncherGridView.swift`、`UI/LauncherPanelController.swift`）：`LauncherFolderStyle` 升级为 `small1x1`（`小 · 1×1`）、`medium2x1`（`中 · 2×1`）、`large2x2`（`大 · 2×2`），自定义 `Codable` 向后兼容旧配置中的 `compact1x1 -> small1x1` 与 `large3x2 -> large2x2`；新建与合并文件夹默认 `.small1x1`，同步补齐 6 套 `Localizable.strings`（每语种 537 条 key）。
- 2D 显式坐标数据模型（`Model/LauncherLayout.swift`）：新增 `LauncherGridPoint`，在 `LauncherLayout` 增加 `gridColumns: Int?` 与 `positions: [UUID: LauncherGridPoint]`（JSON 缺省兼容为空字典，以 UUID 字符串键序列化），并在移除、合并、解散、同步新应用与 `applyPlacements` 中同步维护坐标，保留 `items` 作为向后兼容顺序。
- 纯函数 2D 局部拓扑求解器（新增 `Model/LauncherGridSolver.swift`）：
  - `resolvePlacements`：列数匹配时严格保留保存的 `(column, row)` 与有意留白；窗口列数变化或出现新元素时仅非破坏性适配越界/缺失项，不覆写合法坐标。
  - `solveMove`（基于拖拽起点 `basePlacements` 求解，零累计偏移）：一级空位直放（0 个其他项移动）；二级同尺寸 `1×1` 局部滑移/互换（跳过 `2×1`/`2×2` 文件夹不惊动大文件夹）与多格方向性 1–2 格挤推；三级按占地面积从大到小执行最小曼哈顿距离 BFS 兜底，无关图标原地不动。
  - `solveResize`：文件夹原地扩容越过右边界时先左移至合法列，再复用局部挤推/BFS 仅移开紧邻冲突项。
- 控制器与网格接线：`LauncherGridView` 接入 `resolvePlacements` 渲染并支持 `2×1` 卡片直达槽位与 2D 坐标落点；`LauncherPanelController` 的拖拽落点（含文件夹拖出）与右键切换文件夹尺寸均接入 `solveMove` / `solveResize` 并持久化 `positions` 与 `gridColumns`（本阶段暂不加复杂拖拽动画）。
- 验证：`plutil -lint` 6 套 `.strings` 全通过，`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build` 零警告通过，`swift test` 全部 **779 项**通过（739 应用 + 26 DockPrefsKit + 14 TrashKit），新增 `Tests/DockHarborTests/LauncherGridSolverTests.swift` 8 项回归覆盖旧 JSON 迁移、空位直放、`1×1` 绕过大文件夹、多格挤推、满格 BFS、右边界扩容左移+挤推、列数变化适配与合并保留坐标。暂未覆盖本机 `~/Applications/DockHarbor.app`，待进入阶段 2 或用户确认后再打包安装。

## 启动器桌面阶段 2 改造（三档文件夹视觉升级 + 仿 ColorOS 实时让位与弹簧动效）

- 三档文件夹渲染升级（`UI/LauncherGridView.swift`）：
  - `small1x1`（1×1）：保持普通图标占位，圆角半透明底板 + 2×2 微缩四宫格预览 + 底部标题。
  - `medium2x1`（2×1）：上方横排 3 个紧凑直达纯图标按钮（32–40pt、无子标签、`toolTip` 为应用名、右键管理对应应用）；底部 20pt 标题栏在应用数超过 3 个时显示 `· +N` 溢出提示，点击标题或卡片空白处打开文件夹浮层。
  - `large2x2`（2×2）：升级为 ColorOS 风格 3×3 高密度直达图标网格（8pt 内边距、约 38pt 纯图标无子标签、底部 20pt 标题栏）；`<= 9` 个应用全部直达，`> 9` 个应用前 8 格直达、第 9 格（右下角）显示剩余应用的 2×2 微缩预览点击展开文件夹。
  - `RootTileSignature` 新增 `folderStyle` 字段，确保三档切换、应用增删与图标版本刷新时准确重建文件夹视图。
- 仿 ColorOS 实时让位与落位动效（`UI/LauncherGridView.swift`、`UI/LauncherPanelController.swift`）：
  - 起拖快照 `dragStartPlacements`，原位视图以 `alphaValue = 0` 完全隐藏（保留原始透明度且避免 `isHidden = true` 中断 AppKit 正在跟踪的 `mouseDragged`/`mouseUp` 事件链），生成 `1.06×` 放大带投影的幽灵图标跟随指针；彻底移除旧 3pt 竖向蓝线，改为目标落点柔和半透明圆角占位框。
  - 中心 `50% × 50%` 合并区（`mergeZoneRect`，300ms 停留高亮并取消让位防躲避）与外围/空位挤推区（120ms 防抖后调用 `LauncherGridSolver.solveMove`）分离。
  - `previewPlacements` 变更时在 `NSAnimationContext.runAnimationGroup`（`0.22s`，`CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)`）内通过 `animator().frame` 平滑推开受影响图标；取消或回原格时平滑弹回 `dragStartPlacements`；松手时幽灵先平滑飞入目标格（`0.16s`），原位视图同步复位显示后再提交 `onDrop`（附带 `solvedPlacements` 供 `LauncherPanelController.dropItem` 直接落盘，消除二次闪跳）。
- 验证：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build` 零警告通过，`swift test` 全部 **784 项**通过（744 应用 + 26 DockPrefsKit + 14 TrashKit），新增 5 项单测覆盖 `medium2x1` 3 图标+`+N` 标题、`large2x2` 9 图标与 8+微缩预览、三档样式切换就地重建、`mergeZoneRect` 中心 50% 区域校验，以及真实 AppKit `NSWindow.sendEvent` 拖拽应用与文件夹端到端落盘回归。已完成 Release 固定签名构建并覆盖安装重启 `~/Applications/DockHarbor.app`。

## 启动器与窗口行为稳定性复审修复

- 布局导入要求原版 JSON 的 version、items 与 extraScanPaths 字段，拒绝设置及错误文件。导入替换前自动保留独立旧布局备份。加载、保存、二维求解均过滤超出 256 列、4096 行的无效坐标，保留其余应用、组与合法位置，缺失位置按现有顺序自动补位。
- 外部角标和进度命令在超时后先向进程组发送 SIGTERM，完整宽限期后 SIGKILL，再回收组长；组长提前退出也会清理孙进程。限制输出并防止并行子进程继承无关管道。
- 根网格拖动保留鼠标抓取偏移，2×1/2×2 文件夹从不同位置垂直拖动仍保持原列。松手同步提交控制器布局及持久化，落位动效作为独立、可取消且不拦截鼠标的浮层，关闭面板不会撤销已经提交的落点。
- 窗口激活补充 AXRaise 和跨 Space 菜单延迟操作绑定最新请求令牌、前台进程及目标窗口验证。全屏快速检测使用按 PID 的扫描结果、总 AX 时间预算与仅保留最新待查询的串行队列，辅助窗口或不完整扫描保留已有全屏标记，且普通激活不取消空间切换重采样。
- 验证：Xcode swift build、make test 全部通过（792 项，其中 752 应用、26 DockPrefsKit、14 TrashKit）；新增 8 项并扩展 AppKit 鼠标事件测试至实际 LauncherPanelController 落盘和独立 Store 重新加载，覆盖布局误导入/备份、越界坐标、孙进程残留/输出上限、抓取角落拖拽、松手即保存、过期激活请求和全屏请求合并。六语言资源及 Info.plist lint 通过。Release 构建存在 VolumeService 原有 String(cString:) 弃用警告。
- 已用固定本地身份 Release 打包、严格签名校验、备份旧版并覆盖本机安装，经 LaunchServices 启动及 --diagnose 确认辅助功能权限 granted，designated requirement 一致，安装二进制与构建产物哈希一致。实机连续快速点多窗口、全屏/输入法与 Splits、多段拖拽视觉手感仍待用户验收。

## 复审 P1/P2 收口修复（多窗口轮换、拖拽落位动画、空闲零轮询与 AX 防放大）

- 合并模式多窗口点击与自定义窗口回退（`Model/DockModel.swift`、`Services/WindowService.swift`）：`DockModel.press(_:)` 仅在 `windows.count == 1` 时路由至 `toggleWindow`，多窗口前台应用交由 `activate(_:) -> .cycleOrHide -> cycleWindows(pid, 1)` 正常轮换而不再误最小化焦点窗口；`WindowService.raise(_:pid:)` 在 `kAXRaiseAction` 返回失败/不支持时补充 `kAXMainAttribute = kCFBooleanTrue` 二级回退，覆盖应用已在前台的同进程自定义窗口切换。
- 启动器拖拽落位动画、取消高度回收与文件夹扩容过渡（`UI/LauncherGridView.swift`、`UI/LauncherPanelController.swift`）：`completeRootLanding` 当最终 `solved != previewPlacements` 时改用 `animated: true` 消除快速拖拽（`<120ms`）或合并区短停（`<300ms`）松手瞬间跳变（因 `animator().frame` 同步更新模型 frame，紧随的 `syncViews` 不会打断在途过渡动画）；`cancelDrag()` 恢复起拖前画布与背景高度；右键切换文件夹尺寸通过一次性 `animateNextLayoutChange()` 为既有复用图标补齐 `0.22s` 让位动画（不影响实时缩放窗口与筛选切换）。
- 消除角标与进度服务空闲轮询唤醒（新增 `Services/ConfigFileWatcher.swift`，更新 `Services/BadgeService.swift`、`Services/ProgressService.swift`、`App/AppDelegate.swift`）：使用目录 + 文件双 `O_EVTONLY` `DispatchSourceFileSystemObject` 监听（同时覆盖创建、删除、原子替换与原地覆写），在关闭功能或默认空配置且未开启媒体进度时彻底停用 5s / 4s 定时器（零空闲唤醒），配置文件新增启用源或重新开启功能时自动恢复并立即采样。
- 抑制 `WindowInfoService` 快速切换应用 AX 重扫放大（`Services/WindowInfoService.swift`）：将 `didActivateApplicationNotification` 与 `onDestroyed` 改为按 PID 粒度维护 `pidGenerations`（保留在途扫描中未受影响进程的新鲜结果，全量扫描遇单 PID 过期时保留旧缓存防图标闪烁），应用激活刷新增加 `90ms` 合并防抖，且在途扫描返回时若已有防抖定时器等待则不再提前绕过防抖强行重扫。
- 验证：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build` 零警告通过，`swift test` 全部 **796 项**通过（756 应用 + 26 DockPrefsKit + 14 TrashKit），新增 4 项单测覆盖合并模式前台多窗轮换与单窗最小化、取消拖拽恢复动态扩高、角标/进度空闲零轮询与配置变更自动唤醒。已完成 Release 持久化本地签名构建、`codesign --verify --deep --strict` 与 SHA-256 一致性校验，并覆盖安装重启 `~/Applications/DockHarbor.app`（`designated requirement` 一致，LaunchServices `--diagnose` 确认辅助功能 `granted`、自动化与屏幕录制 `已授权`）。暂未 `git commit` 或推送，待现场验收后统一提交。

## 启动器 One UI Pop-up Folder 就地气泡展开改造

- 就地锚定、弹性列数与超大文件夹封顶（`UI/LauncherGridView.swift`）：新增纯函数 `folderPopupLayout(...)`，读取被点文件夹在 `rootTargets` 中的 `sourceFrame`，气泡中心优先对齐原文件夹中心并 clamp 到当前可视区 `[12, width - w - 12]` × `[visibleOriginY + 14, max(..., visibleOriginY + minimumHeight - h - 14)]`；更新 `cachedFolderOverlay` 缓存键纳入 `sourceFrame` 与 `minimumHeight`。列数按应用数弹性适配（0–3 用 3 列、4–12 用 4 列、13–24 用 5 列、25+ 用 6 列，并受窗口可容纳最大列数限制），去掉 `max(160, ...)` 硬保底且保留空文件夹单行居中占位；气泡最大高度封顶在可视区高度的 76%，不再撑大外层主桌面高度。
- 内嵌标题栏、One UI 视觉质感与锚点弹出动效（`UI/LauncherGridView.swift`、`UI/LauncherPanelController.swift`）：
  - 底层桌面弱化透明度统一为常量 `dimmedRootAlpha = 0.45`（消除拖拽取消/落位闪回 `0.14`）；气泡拆为外层阴影容器（`masksToBounds = false`）+ 内层 `NSVisualEffectView(.popover)` 圆角卡片（18pt 圆角 + 1pt 自适应描边 + 柔和投影）。
  - 顶部内嵌可点击改名标题（方案 A：复用 `requestName` 原生弹窗）与右侧 `xmark.circle.fill` 关闭按钮，隐藏主面板右上角孤立的 `folderBackButton`；首次展开以原文件夹中心为缩放原点执行 `CATransform3D` `0.86 → 1.0` + `opacity 0 → 1`（`0.18s easeOut`）弹出动效（零 `anchorPoint` 位移风险）。
- 超大文件夹独立纵向滚动与拖拽坐标系适配（`UI/LauncherGridView.swift`、`UI/LauncherPanelController.swift`）：超长内容区使用独立 `LauncherFolderScrollView`（overlay 纵向滚动条、吸收滚轮事件），主桌面 `LauncherDesktopScrollView` 在文件夹展开时锁定滚轮防冒泡；文件夹内拖拽自动转换 `folderDocumentView` 坐标系、保留重排后的内部滚动位置、支持内部 `autoscroll`，拖出气泡经 `280ms` `outsideArmed` 后无缝切回外层桌面实时让位与滚动。
- 验证：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build` 零警告通过，`swift test` 全部 **798 项**通过（758 应用 + 26 DockPrefsKit + 14 TrashKit），新增 2 项回归覆盖弹性列数、就地锚定 clamp、76% 高度封顶、空文件夹防塌陷以及 39 应用超大文件夹内部滚动且不撑大桌面高度。已完成 Release 持久化本地签名构建、`codesign --verify --deep --strict` 与 SHA-256 一致性校验，并覆盖安装重启 `~/Applications/DockHarbor.app`（`designated requirement` 一致，LaunchServices `--diagnose` 确认辅助功能 `granted`、自动化与屏幕录制 `已授权`）。

## 交互状态机回归防线与全仓零告警加固

- 轻量可测接缝与历史告警清零：为 `DockModel`（点击激活快照/URL 覆写）、`WindowService.performAXRaiseOrMain`、`WindowInfoService`（`startImmediately` 与可注入扫描/激活钩子）与 `LauncherGridView` 补齐零行为变更测试接缝；将 `BadgeService` / `ProgressService` 文件变更指纹由 `Double` mtime 升级为 `ConfigFileStamp`（`sec`/`nsec`/`size`/`inode`），彻底避免浮点精度与同刻覆写漏检；修复 `VolumeService.swift` 的 `String(cString:)` 弃用警告及 2 处测试告警，达成全仓 Debug / Test / Release 零警告。
- 新增 4 套回归测试套件：`DockInteractionStateTests`（完整合并/分窗 × 单窗/多窗 × 前台/后台 × 正常/最小化/不可达/隐藏点击矩阵 + `AXRaise → AXMain` 回退）、`LauncherDragStateMachineTests`（`<120ms` 快拖动画、合并区 `<300ms` vs `>=300ms`、弹窗拖出 `<280ms` 取消 vs `>=280ms` `outsideArmed` 锁定回移）、`FolderPopupLayoutTests`（0–50 应用全档位弹性列数、四角及滚动视口 Clamp、极窄屏与 `anchorNormalized` 边界）、`BackgroundResourcePolicyTests`（无配置文件零轮询、`WindowInfoService` 高频激活 4 连跳合并防抖与单 PID 失效不丢弃同批结果）。
- 验证：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build` 与 `swift test` 零警告通过，全部 **809 项**测试通过（769 应用 + 26 DockPrefsKit + 14 TrashKit）；作为大文件结构拆分前的本地基线提交。

## 6 个核心大文件零行为变更结构拆分

- 在本地基线提交 `2a18de9` 之上，按职责与现有 `MARK`/`extension` 边界将 6 个超千行核心文件无损拆分为 25 个同模块 Swift 文件（严格不夹带任何业务逻辑变更，仅放宽跨分片必要成员可见性）：
  - `AppDelegate`（1,835 行 → 5 文件）：`AppDelegate.swift`（580）、`AppDelegate+BarInteraction.swift`（153）、`AppDelegate+BarMenus.swift`（620）、`AppDelegate+BarMenuActions.swift`（314）、`AppDelegate+PreferencesAndStatus.swift`（183）。
  - `LauncherPanelController`（1,743 行 → 4 文件）：`LauncherPanelController.swift`（849）、`LauncherPanelController+Table.swift`（192）、`LauncherPanelController+DesktopActions.swift`（615）、`LauncherPanelControls.swift`（95）。
  - `LauncherGridView`（1,594 行 → 4 文件）：`LauncherGridView.swift`（317）、`LauncherGridView+FolderPopup.swift`（317）、`LauncherGridView+Dragging.swift`（665）、`LauncherGridTileViews.swift`（332）。
  - `PreferencesView`（1,456 行 → 6 文件）：`PreferencesView.swift`（93）、`PreferencesAppearancePane.swift`（206）、`PreferencesContentsPane.swift`（343）、`PreferencesBehaviourPane.swift`（545）、`PreferencesGeneralPane.swift`（234）、`PreferencesLauncherPane.swift`（51）。
  - `WindowService`（1,301 行 → 3 文件）：`WindowModels.swift`（117）、`WindowService.swift`（804）、`WindowService+Scanning.swift`（388）。
  - `BarContentView`（1,283 行 → 3 文件）：`BarContentView.swift`（754）、`BarContentView+KeyboardAndA11y.swift`（197）、`BarContentView+DragAndDrop.swift`（341）。
- 验证：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build` 与 `swift test` 均零警告通过，全部 **809 项**测试 100% 通过（769 应用 + 26 DockPrefsKit + 14 TrashKit）；将同步完成本地提交并覆盖安装 Release 版本至 `~/Applications/DockHarbor.app`。

## 架构加固复审收口（2026-12-31）

- 基于本地提交 `c0b2d03` 增量修复复审发现的三项 P1，采用语义 B。普通合并应用由底栏点击入口进入 `DockModel.press`，前台多窗循环、后台先激活，单窗维持切换/最小化行为；只有布局求解器因空间不足生成的 `groupedWindows` 才打开窗口选择菜单。右键窗口菜单保留。跨 Space 全屏窗口无 AX 句柄时，结合实际计数阻止把唯一可达窗口误当作单窗最小化。
- 合并 `DockModel` 测试与正式激活决策，测试仅替换运行状态及系统动作，统一普通应用、独立窗口失败兜底和指定副本的激活路径。明确 `WindowService.raise` 的返回值为请求已处理，保留 AXRaise → AXMain → 应用前台激活的兼容性兜底，并验证两项 AX 操作失败后不会重复打开应用。
- `WindowInfoService` 默认仍使用原来的主队列延迟调度。测试可控制同一套 DispatchWorkItem 的交付时间，手动服务隔离真实桌面通知；重写快速激活与在途扫描失效用例，并保留真实默认调度集成测试。
- 新增 5 项回归测试，覆盖底栏真实点击处理入口、自动合并菜单、跨 Space 计数、AX 双失败、指定应用副本及真实调度等路径（部分用例合并多个断言）。Debug `swift build` 通过，三次连续全量 `swift test` 均为 **814/814**（774 DockHarbor + 26 DockPrefsKit + 14 TrashKit），另用独立临时构建目录冷构建及全量测试再次 814/814。最终四次全量测试零编译警告，Info.plist 与六语言 strings lint、`git diff --check` 均通过。
- 后续推进顺序保持控制面板、独立 CLI 进程托管、启动器网格插件。拖拽会话提取和动画/取消恢复的扩展回归留到网格插件开发前。当前仅源码及测试验证，真实桌面多窗口操作尚待验证，尚未覆盖安装新版本或提交发布。

## Toolbox Phase 1（2026-12-31）

- 新增独立 SwiftPM 库 `HarborToolboxKit` 和 `HarborToolboxKitTests`。启动器桌面/所有应用/工具箱使用三页面状态，工具箱独立托管双栏 SwiftUI 内容、搜索、参数焦点、图钉与模态保护；无新增底栏按钮。启动器状态点走 ScreenCoordinator 和 ItemView 的轻量更新通路，设置窗口新增工具箱页。
- 两个内置工具通过模块内注册描述符接入。键盘清洁锁只拦截键盘事件，默认 5 分钟（2/5/15 分钟可选），鼠标解锁窗、单调时钟到期释放、睡眠/锁屏/显示器变化/安全输入/事件钩子异常均有保护；未开启时不创建 Tap；滚轮反转只处理离散事件并持久化设置。全局快捷键在清洁锁期间挂起。
- CLI 引擎使用独立串行队列与 posix_spawn，支持 oneshot/service/pty、输入/中断、启动/停止/重启、stdout/stderr、就绪匹配及超时提示、单实例与可选失败退避熔断。PTY 通过签名后的同一可执行文件进行早期子进程入口，login_tty 建立控制终端再 exec，不弹终端窗口。环形日志每流最多 500 行/256 KiB，工具箱关闭时取消前台日志刷新，UI 异步读取状态快照。普通退出（含 SIGTERM 处理入口）等待托管进程组清理；异常终止后按 PID 与启动时间校验残留组长并显示可停止状态。
- 一工具一 JSON、目录及文件事件热重载、添加/编辑/试跑、四种参数类型、工具排序显隐、PATH 缓存与登录 shell 同步已实现。配置变更不自动启动或停止当前进程；手动重启应用新配置。使用前可见 [TOOLBOX.md](TOOLBOX.md) 的清单字段与生命周期边界。detached、跨系统重启托管、完整 TUI 和网格插件仍按修订方案延后。
- 验证：最终全量 `swift test` **828/828**（775 DockHarbor + 13 HarborToolboxKit + 26 DockPrefsKit + 14 TrashKit），零编译警告。包括真实子进程 argv/stdout/stderr、快速退出、超时、单实例、父进程先退出后的组清理、正常 shutdown、三次异常熔断、修改配置手动重启、PTY 控制终端和输入、日志边界、配置校验、滚动事件及启动器第三页/图钉。六语言资源覆盖与 lint、git diff --check 均通过。使用原固定签名完成 Release 构建，strict codesign 验证和已安装版 designated requirement 一致；签名包内 PTY 入口额外验证了真实控制终端、行输入和 Ctrl+C。
- 尚待本机交互验收：实际键盘清洁/解锁和滚轮硬件兼容、macOS 输入权限状态、工具箱面板多屏/全屏/中文 IME、正常退出后的实机状态。没有修改实际系统输入设置或替换正在运行的安装，未提交、未发布。

## 原生工具目录与按需装配加固（2026-12-31）

- 在已实现的 Toolbox Phase 1 基础上增量演进，没有重复搭建 CLI 引擎或启动器。新增统一 `ToolboxTool` 运行时协议、独立 `ToolboxToolDefinition` 分类/交互元数据与懒加载工厂、`ToolboxNativeCatalog` 生命周期管理、`ToolboxHostContext` 宿主接口。浏览、搜索、上墙、排序与快捷键注册均不创建工具运行实例；已启用且显式要求持久恢复的工具除外。键盘锁与滚轮反转自身负责运行状态和选项，`ToolboxInputCoordinator` 合并输入声明、处理回滚失败和锁定到期，主应用保留原有辅助功能与快捷键协调接口。
- 工具箱顶部默认展示用户上墙项目，目录按键鼠与输入、桌面与系统、音视频与显示、效率动作分组。支持设置页勾选、拖拽排序与上下移、面板右键上墙/取消上墙；搜索覆盖所有已实现原生工具，未上墙仍可触发；运行中筛选可看到隐藏的活跃工具。原生区内部滚动且限制高度，保留双栏 CLI 工作台。旧的 `showKeyboard`、`showScroll`、滚轮与清洁锁设置自动迁移到稳定工具 ID 的通用选项字段。
- 复用现有 ShortcutRecorder 与 Carbon GlobalHotKey，新增独立工具快捷键绑定。没有默认抢占任何组合键；检查文本输入、已知系统快捷键、底栏快捷键及工具间重复绑定，运行时注册失败明确提示。显式绑定在工具隐藏后仍有效；键盘锁期间与快捷键录制期间暂停 DockHarbor 的全局注册。
- [TOOLBOX.md](TOOLBOX.md) 增加产品候选准入及分批路线。未来原生工具单独评估并接入，不批量实现在本轮；继续保留 detached/跨应用重启 PTY 的独立监督服务边界。
- 回归验证：新增 9 项测试（30 个模拟工具目录懒加载、隐藏搜索、持久化迁移及排序、明确恢复、输入声明回滚及拒绝、快捷键冲突），全部 **837/837**（777 DockHarbor + 20 HarborToolboxKit + 26 DockPrefsKit + 14 TrashKit）通过，最终连续两次全量测试通过且零编译警告。六语言资源覆盖与 lint、git diff --check 均通过。Release 使用原固定本地签名构建并验证通过，designated requirement 与已安装版本一致。真实快捷键注册、拖放排序、键盘锁和鼠标设备兼容仍待实机验收；未覆盖安装、未提交、未发布。

## 工具箱交互收口与本机安装（2026-12-31）

- CLI 编辑器忽略空白参数行，保留非空参数原始空格；未编辑参数的既有 JSON 清单保留原 argv。试跑采用独立临时 ID、禁止自动重启、输出仅留在编辑器，支持查看失败/退出码、日志及停止后再次试跑；关闭编辑器或工具箱时停止并清理临时进程。保存正式配置需等待试跑结束。
- 工具箱 Esc 在非搜索输入框先归还焦点，在搜索框先清空检索；无搜索内容且未固定时关闭，固定时保持面板。保留输入法组合文本处理及模态窗口焦点。
- PATH 文本编辑使用本地草稿，回车、失焦或离开设置页才提交，值未改变不重复写盘。登录 Shell 同步继续复用原流程。detached 保持后续独立监督服务范围。
- 验证：最终 `make test` **840/840**（777 DockHarbor + 23 HarborToolboxKit + 26 DockPrefsKit + 14 TrashKit），零编译警告；六语言覆盖、plist lint、git diff --check 通过。固定本地签名 Release 构建、严格签名验证及覆盖安装均成功；安装二进制与构建产物 SHA-256 一致，旧版已备份于本机版本备份目录。LaunchServices 启动新版及诊断确认辅助功能 granted、屏幕录制已授权。未提交、未发布。真实操作验收仍待用户，重点为试跑纠错/停止、固定与搜索 Esc、PATH 编辑，以及键盘锁和鼠标硬件兼容。

## 启动器 macOS HIG 视觉重构与桌面 Phase 2 增强（2026-12-31）

- **视觉壳体与信息架构重组**（`UI/LauncherPanelController.swift`、`UI/LauncherPanelControls.swift`、`UI/LauncherPanelController+Table.swift`、`Windowing/LauncherPanel.swift`）：
  - 主面板材质升级为中性 `.hudWindow`、`22pt` 圆角与 `0.5pt` 内高光，默认尺寸调整为 `740 × 624pt`。
  - **顶部第一行**：全宽搜索框（`36pt`）+ 全局 `📌 Pin` 按钮（升级为 `LauncherPanelController.isPinned`，跨 3 个 Tab 生效并与 `HarborToolboxController` 双向同步，保留 `ToolboxLauncherTests` 既有契约）+ 统一 `···` 菜单（移除独立齿轮按钮，将 `Settings…` 统一收至 `···` 底部并由 `LauncherPanel` 拦截 `⌘,`）。
  - **顶部第二行**：左侧替换为无蓝底的中性磨砂 `LauncherSegmentedControl`（桌面 / 所有应用 / 工具箱）；右侧在桌面 Tab 为纯文字下划线范围筛选（`LauncherFilterPill`：全部 / 个人收藏 / 最近使用的应用），在所有应用 Tab 显示应用计数。
  - **内容区与单行底栏**：滚动区底部叠加 `22pt` 非交互渐隐遮罩（`LauncherScrollFadeView`）；`All Apps` 选中行由实心蓝改为柔和磨砂高亮（`LauncherRowView`）；底部压缩为 `44pt` 单行底栏，左侧为 `📁 Applications · N`，右侧采用零私有 API 的稳妥组合——独立 `Sleep` 月亮按钮 + `1×14pt` 分割线 + 向上弹出的电源菜单（`Sleep`、`Log Out…`、分割线、`Restart…`、`Shut Down…`）。
- **桌面大文件夹、三档密度、`2×2` 无卡片大图标与一键整理**（`Model/LauncherLayout.swift`、`UI/LauncherGridView.swift`、`UI/LauncherGridTileViews.swift`、`UI/LauncherPanelController+DesktopActions.swift`）：
  - 大文件夹卡片改用 `20pt` 圆角毛玻璃容器，标题移至卡片外底部与相邻应用基线对齐；`2×2` 内 `≤ 4` 个应用居中排布 `2×2` 缩略图，`> 4` 个应用排布 `3×3` 直启网格。
  - 新增 `LauncherGridDensity` 三档网格密度（宽松 6 列 / 标准 7 列 / 紧凑 8 列），持久化至 `UserDefaults`（`launcherGridDensity`），可在桌面 `···` 菜单切换并带平滑过渡。
  - `LauncherApplication` 新增向后兼容的可选字段 `isLarge: Bool?`，`LauncherItem.span` 返回 `(2, 2)`，支持在根桌面右键切换 `2×2` 无卡片等比大图标（复用 `LauncherGridSolver.solveResize` 局部推开邻近项，悬停才显示微弱底框；移入或合并进文件夹时自动清除 `isLarge`）。
  - 桌面 `···` 菜单新增 4 种自动整理（紧凑补洞、大块与文件夹优先、按名称 A–Z、按最近使用），整理前记录 `(items, positions, gridColumns)` 内存快照并通过底部 `LauncherUndoToastView` 提供 4 秒一键撤销。
- **工具箱视觉统一与双箭头修复**（`Sources/HarborToolboxKit/UI/ToolboxPanelView.swift`）：
  - 内置开关升级为 macOS 控制中心风格（中性磨砂卡片 + 开启态 `#0A84FF` 圆形蓝底白标）；选项菜单使用 `.menuIndicator(.hidden)` + `ellipsis` 修复双箭头（`∨ ⌄`）缺陷；移除工具箱内重复的 Pin 与配置目录按钮，筛选改为纯文字 `All / ● Running`，空 CLI 列表改为居中磨砂卡片。
- **6 语言本地化同步与校验**（`Resources/{en,zh-Hans,zh-Hant,ja,ko,es}.lproj/Localizable.strings`）：
  - 使用仓库自带 `LocalizationScanner.swift` 扫描校验，移除 3 条已废弃旧键（`Desktop Options`、`Keep toolbox open`、`Open Applications Folder`），补齐 20 条新增词条并按各语种 macOS 桌面工具习惯地道本地化（如繁中 `格線密度` / `還原` / `依名稱排序`、日语 `ゆったり · 6列` / `空きを詰めて整列` / `取り消す`、韩语 `여유롭게 · 6열` / `빈 공간 없이 정렬` / `실행 취소`、西语 `Compactar espacios` / `Deshacer`）。
  - 6 套 `Localizable.strings` 均通过 `plutil -lint`，且官方扫描器核验 `MISSING = 0`、`ORPHANS = 0`、全语种键集严格一致。
- 初次独立复审发现跨模块访问导致编译失败、撤销覆盖后续编辑、大图标拖拽尺寸不一致、窄窗口筛选栏越界、图标预热尺寸失配，以及原有文件夹测试依赖旧的视图层级。

## 启动器 UI 复审收尾（2026-12-31）

- 工具箱公开打开配置目录操作，主程序不直接访问模块内部路径；设置页也复用同一操作。
- 自动整理仅在实际保存产生变化后提供撤销；后续成功的布局修改立即使旧撤销失效，回调再核对整理后的布局，避免覆盖重命名、拖拽、目录同步或布局导入。
- 根桌面 2×2 应用拖拽的预览、右边界和落点均使用实际 span。保留旧 JSON 兼容并在布局规范化时清除文件夹内的大图标属性。
- 根据实际顶部控件宽度切换单行或双行筛选布局，隐藏筛选不再参与其他页面的横向布局。分段按钮同步选中状态。
- 普通图标及缩略图统一复用 56pt 预热栅格，大图标使用有界的高分辨率栅格；不同显示尺寸通过图像副本调整。切换密度复用普通图标及紧凑文件夹视图，复杂卡片必要时重建内容并沿用重排位置动画。
- 修复 4 项受新文件夹卡片层级影响的旧测试，新增 5 项回归测试，覆盖布局 JSON、密度与视图复用、自动整理撤销、2×2 拖拽、窄窗口及跨 Tab Pin。全量 `make test` **845/845**（782 DockHarbor + 23 HarborToolboxKit + 26 DockPrefsKit + 14 TrashKit），无编译警告。六语言键集与覆盖检查、Info.plist 和 strings lint、`git diff --check` 均通过。
- Release 按原固定本地签名构建，严格签名检查和 designated requirement 比对通过。覆盖安装至本机既有安装路径，旧版移入本机版本备份目录，新旧构建与安装的二进制校验确认安装产物一致。通过 LaunchServices 启动新版后诊断确认辅助功能 granted、屏幕录制已授权。实际操作的动画流畅性、窄屏六语言可读性以及长周期 CPU/内存待实机验收。

### 接续与验收

当前工作区为本轮 UI 重构及审查修复，尚未提交。项目根运行 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make test` 可复验 845 项测试。下一步使用已安装版本验收大图标拖拽、自动整理撤销、密度切换、窄窗口与跨页面固定，随后按共享提交规范收口。

## 本地版本收尾（2026-12-31）

- 完成启动器与工具箱界面迭代、布局和交互回归修复，修正离散滚轮耦合增量重复取反。新增 TOOLBOX-ROADMAP.md，整理工具箱候选能力、实现边界及验收顺序。
- 全量 make test 845/845 通过，无编译警告。固定签名 Release 已覆盖本机安装，辅助功能与屏幕录制授权保留。鼠标与触控板的实际滚动体验仍需设备验证。

## CI 兼容修复（2026-12-31）

- GitHub CI 使用 Swift 6.3.3，PTY 集成测试因固定 Swift Build 产物路径找不到宿主可执行文件而失败。make test 现在通过 SwiftPM 的 --show-bin-path 提供真实产物路径，直接 swift test 则兼容标准 debug 路径。PTY 控制终端、行输入和退出状态断言保留。
- 本地使用 Xcode 工具链运行 make test，845/845 通过，无编译警告；直接运行 swift test --filter ptyHasControllingTerminalAndAcceptsInput 也通过。远端 CI 结果见本次提交对应 Actions 运行。
- 首次远端复验 PTY 通过，另有进程组清理和废纸篓主线程响应测试因 CI 调度延迟失败。进程组测试改为显式文件同步，避免子进程在测试发出停止请求前自然退出；状态等待超时现在明确失败。废纸篓测试保留阻塞发送器与主线程释放契约，放宽调度时限。本地全量 845 项及两项定向复验通过。
- 第二次远端复验上述三项均通过，但五项其他异步服务用例在高负载下错过时限。CI 明确传入 --no-parallel，降低 AppKit、文件监听及子进程集成测试之间的竞争；本地默认执行方式保留。使用相同 CI 参数 make test SWIFT_TEST_FLAGS=--no-parallel 本地全量 845/845 通过。

## 工具箱混排界面复审与安装（2026-12-31）

- 本轮工作区新增 1×1 / 2×1 / 2×2 工具卡片混排、尺寸偏好、工具目录、编辑布局及运行中筛选。复审修复四项问题：卡片拖拽由 AppKit 拖拽会话结束回调清理，目标离开不提前释放面板保护，拒绝外部无关文本拖入，退出编辑或关闭面板统一清理；工具箱筛选栏复用紧凑换行策略，隐藏筛选栏不约束其他页面；紧凑卡片提供选项按钮与右键菜单；本地化扫描识别显式标记的标点开头键并忽略 SF Symbol 名称。
- 新增四项测试，覆盖拖拽状态与排序契约、紧凑卡片选项可用且无运行实例、窄宽布局及筛选状态保留、本地化扫描。定向测试通过，全量 make test SWIFT_TEST_FLAGS=--no-parallel **851/851**（784 DockHarbor + 27 HarborToolboxKit + 26 DockPrefsKit + 14 TrashKit），无编译警告；六语言键集、源字符串覆盖及 Info.plist/strings lint、git diff --check 通过。
- 原固定签名 Release 构建成功，新旧 designated requirement 一致，严格签名校验通过，覆盖安装后产物校验一致，LaunchServices 诊断确认辅助功能、屏幕录制及废纸篓 Automation 权限保留。旧版已备份。实际卡片拖放/取消、紧凑卡片菜单与不同语言窗口观感仍待实机操作验收。本轮未提交、未推送。

## 启动器内容区零高度回归修复（2026-12-31）

- 本机启动器桌面内容空白，原布局文件仍完整（71 项、71 坐标）。实机 AX 检查定位到高面板下 scroll area 高度为 0，图标依然存在。旧代码新增回归用例复现此问题。顶部与底部分隔线增加必需的 1pt 高度约束；工具箱 NSHostingView 禁用内容驱动的尺寸约束，由宿主面板管理实际可视区。
- 新增 71 项桌面夹具的高面板/三页切换测试，旧版失败、修复后通过，验证分隔线高度、滚动区域几何与图标交集。全量 make test SWIFT_TEST_FLAGS=--no-parallel **852/852**（785 DockHarbor + 27 HarborToolboxKit + 26 DockPrefsKit + 14 TrashKit），六语言及 plist lint、git diff --check 通过，无编译警告。
- 固定签名 Release 覆盖安装并启动，严格签名及新旧 requirement 一致，安装二进制与构建产物校验一致，辅助功能、屏幕录制和废纸篓 Automation 权限保留。实机再次呼出同尺寸 740×1052 面板，AX 确认滚动区域恢复为 740×907，71 项布局及位置仍完整。旧安装和布局文件已备份。未提交、未推送。

## 最新工作区测试与覆盖安装（2026-12-31）

- 对当前未提交的启动器与工具箱 UI 版本重新运行 `make test SWIFT_TEST_FLAGS=--no-parallel`，852/852 通过，六语言与配置检查通过，构建无编译警告。Release 构建成功。
- 使用原固定本地签名覆盖安装至 `~/Applications/DockHarbor.app`，旧版备份至本机 Previous Builds 目录。严格签名验证通过，designated requirement 与原安装一致，安装二进制 SHA-256 与构建产物一致。
- LaunchServices 启动成功，诊断确认辅助功能、屏幕录制及废纸篓自动化授权仍有效。真实拖拽、窄面板与多屏交互待用户实测。未提交、未推送。

## 新版底栏工作区重装（2026-12-31）

- 首次全量测试发现中频应用右键菜单移除后遗留两条无引用文案，已在六语言资源中同步清理。重跑 `make test SWIFT_TEST_FLAGS=--no-parallel`，852/852 通过，plist/strings lint 和 diff 检查通过，无编译警告。
- 原固定签名 Release 构建并覆盖安装，旧版已备份。严格签名与二进制一致性检查通过，LaunchServices 启动和诊断确认辅助功能、屏幕录制、废纸篓自动化权限保留。未提交、未推送。

## 贴底满宽底栏精修与隐藏应用宫格抽屉（2026-12-31）

- **贴底满宽底栏四项视觉精修与最右侧拖拽换位**（`Model/Settings.swift`、`Model/DockItem.swift`、`Model/DockModel.swift`、`Services/IconService.swift`、`UI/ItemView.swift`、`UI/BarContentView.swift`、`UI/BarContentView+DragAndDrop.swift`、`App/AppDelegate+BarMenus.swift`）：
  - 移除启动台图标负边距溢出，带标题任务胶囊图标按 `iconSize * 0.12` 做光学内缩（不改动 `BarMetrics` 兼容布局单测）；建立非活跃轻底 / 悬停高亮 / 前台磨砂亮卡 + 底部居中 `16×2.5pt` 指示条三层状态层级，提醒态改为温和琥珀色呼吸底色与底部脉冲条。
  - 顶部横线改为随明暗外观切换的微弱内高光，废纸篓角标高度收紧至 `0.36×` 配 `0.5pt` 柔边；隐藏应用入口升级为 86% 光学比例的 2×2 磨砂小文件夹预览图标，底栏与右键菜单软退场旧中频应用（保留底层持久化接口兼容既有单测）。
  - 新增 `Settings.overflowBeforeTrash`（默认 `true`），允许隐藏应用与废纸篓在最右侧区间内拖拽互换顺序，插入光标与落点严格锁定在该尾组区间内。
- **隐藏应用独立磨砂宫格抽屉 `NSPanel`**（新增 `UI/HiddenAppsPanelController.swift`，更新 `UI/BarContentView.swift`、`UI/BarContentView+DragAndDrop.swift`、`App/AppDelegate.swift`、`App/AppDelegate+BarInteraction.swift`）：
  - 替换掉新版 macOS 下会吞图标且在纯白窗口上透底泛灰的原生 `NSMenu`，改用无边框非激活浮层 `NSPanel` 叠加防透底半透明压层与 `0.75pt` 细描边；距 Dock 顶边留出 `8pt` 呼吸间距，外圆角 `16pt` / 内边距 `8pt` / 单格圆角 `10pt`，自动对齐 2×2 图标并做屏幕防裁切。
  - 支持 1–3 列自适应宫格（`76×74pt` 单格、`36pt` 图标，超 3 行可滚动）、顶部 `已隐藏的应用 · N` 与「全部显示」图标按钮、悬停右上角快捷退出、右键「显示 / 退出 / ⌥ 强制退出」，并在 `AppDelegate.refresh()` 中实时同步隐藏应用列表；六语言 `Localizable.strings` 同步补全 `"Show All"` 词条。
- **验证状态**：新增及修改 Swift 文件（含 `BarKeyboardFocusTests.swift`）均通过 `swiftc -parse`，六语言 `Localizable.strings` 通过 `plutil -lint`。待本机运行 `make test SWIFT_TEST_FLAGS=--no-parallel` 与固定签名 Release 覆盖安装验收；未提交、未推送。

## 隐藏应用抽屉与底栏迭代复审收口

- 系统尾组换位经统一设置入口保存，独立于应用排序方式。抽屉按应用身份与可见内容复用图标视图，保留滚动位置；菜单期间延迟重排，恢复、退出及强制退出前核对当前隐藏进程身份。
- 抽屉复用启动器安全区域几何，按可用宽度调整列数与滚动高度，在 Space、显示器及设置改变时关闭。
- 底栏布局存储升级为版本 2，一次性移除旧中频自动固定项，保留文件夹与内部链接，后续手动固定按普通文件夹处理。清理旧专用分组、图标及菜单操作和过时测试，六语言资源与网站同步。
- 新增四项回归测试覆盖换位排序、三边安全区、迁移及重新固定、图标复用。全量 make test SWIFT_TEST_FLAGS=--no-parallel 852/852 通过，六语言及 plist lint、diff 检查通过，无编译警告。已完成固定本地身份 Release 零警告构建、`codesign --verify --deep --strict`、SHA-256 一致性校验并覆盖安装重启 `~/Applications/DockHarbor.app`（designated requirement 一致，LaunchServices `--diagnose` 确认辅助功能 `granted`、自动化与屏幕录制 `已授权`）。真实桌面交互待实机复验，本次提交推送至 `origin/main`。
