# DockHarbor 基础架构加固复审

## 一、一分钟结论

**VERDICT: PARTIAL（部分通过）**

架构拆分有实际价值，进入下一阶段前建议优先补齐多窗口点击契约及测试稳定性。

| 审查项目 | 评价 |
|---|---|
| 核心文件瘦身 | 通过 |
| 模块职责解耦 | 部分通过 |
| 交互状态机回归保护 | 部分通过 |
| 后台资源管理 | 基本通过 |
| 自动化测试稳定性 | 未通过 |
| 下一阶段扩展准备度 | 有条件通过 |

三个关键事实

1. 多窗口测试直接调用 DockModel.press，实际点击可能先弹窗口菜单，绕过循环切换路径。
2. 文件拆分扩大了多个原私有状态的模块内可访问范围，尤其是 LauncherGridView。
3. 独立冷构建首次测试 808/809 通过，失败项单测及第二次全量重跑通过。

审查时仓库位于 main，HEAD 为 c0b2d03，上一轮基线为 2a18de9，领先 origin/main 五个提交，工作区干净。本次仅审查和验证，未修改源码、提交、安装或发布。

## 二、文件瘦身与解耦核验

### 当前最大的十个 Swift 文件

Sources/DockHarbor 共 29,590 行，约 1.28 MiB。

| 排名 | 文件 | 行数 | 体积 |
|---:|---|---:|---:|
| 1 | DockModel.swift | 1092 | 48.2 KiB |
| 2 | ItemView.swift | 989 | 45.0 KiB |
| 3 | LauncherPanelController.swift | 849 | 37.4 KiB |
| 4 | WindowService.swift | 804 | 41.2 KiB |
| 5 | BarContentView.swift | 754 | 34.0 KiB |
| 6 | Settings.swift | 737 | 36.6 KiB |
| 7 | AppUninstallerService.swift | 676 | 29.3 KiB |
| 8 | LauncherGridView+Dragging.swift | 665 | 29.2 KiB |
| 9 | WindowInfoService.swift | 642 | 29.6 KiB |
| 10 | UninstallSheetController.swift | 627 | 27.8 KiB |

### 拆分前后

| 核心文件 | 拆前行数 | 当前主文件 | 拆分文件数 | 拆后合计 | 解耦评价 |
|---|---:|---:|---:|---:|---|
| AppDelegate | 1835 | 580 | 5 | 1850 | 部分解耦 |
| LauncherPanelController | 1743 | 849 | 4 | 1751 | 部分解耦 |
| LauncherGridView | 1594 | 317 | 4 | 1631 | 状态耦合较重 |
| PreferencesView | 1456 | 93 | 6 | 1472 | 良好 |
| BarContentView | 1283 | 754 | 3 | 1292 | 部分解耦 |
| WindowService | 1301 | 804 | 3 | 1309 | 相对合理 |

对比 private/fileprivate 声明文本得到下表。包含方法和计算属性，不能等同于新增公共 API 数量。

| 文件 | 原私有声明消失数量 | 包含 var 的声明 |
|---|---:|---:|
| AppDelegate | 59 | 22 |
| LauncherPanelController | 62 | 28 |
| LauncherGridView | 60 | 45 |
| PreferencesView | 0 | 0 |
| BarContentView | 26 | 16 |
| WindowService | 2 | 0 |

### 扩展准备度

- [AppDelegate](Sources/DockHarbor/App/AppDelegate.swift#L19) 仍集中持有大量服务。控制面板和 CLI 托管应各有独立生命周期，入口负责连接。
- [LauncherPanelController](Sources/DockHarbor/UI/LauncherPanelController.swift#L54) 同时管理筛选、导航、滚动、菜单、模态与窗口尺寸。建议收拢面板会话状态。
- [LauncherGridView](Sources/DockHarbor/UI/LauncherGridView.swift#L45) 共享拖拽、合并、文件夹、动画和缓存状态。[LauncherItem](Sources/DockHarbor/Model/LauncherLayout.swift#L118) 目前围绕应用和文件夹建模。接入 2×1、2×2 插件前建议分离拖拽会话和渲染入口，保留布局求解器。
- [PreferencesTabController](Sources/DockHarbor/UI/PreferencesTabController.swift#L49) 的设置分区相对独立，后续扩展成本较低。
- [BarContentView](Sources/DockHarbor/UI/BarContentView.swift#L43) 已有 Delegate，适合接入独立控制面板。点击处理目前位于拖拽扩展文件，后续可按职责调整。

| 计划功能 | 准备度 | 建议 |
|---|---|---|
| 底栏下拉控制面板 | 较好 | 复用 Delegate，新增独立浮窗控制器 |
| 2×1 / 2×2 网格插件 | 一般 | 复用布局求解器，收拢拖拽与渲染职责 |
| 无终端窗口 CLI 托管 | 不足 | 独立管理进程生命周期、日志、停止与重启 |
| 新增设置项 | 良好 | 沿用现有设置分区 |

## 三、四条高危回归防线

### 实际测试

使用完整 Xcode 工具链和独立临时构建目录运行 swift test。

| 项目 | 结果 |
|---|---|
| 冷构建 | 47.27 秒 |
| 首次完整命令 | 68.04 秒 |
| DockHarborTests | 768/769 |
| DockPrefsKitTests | 26/26 |
| TrashKitTests | 14/14 |
| 首次总通过率 | 808/809，99.88% |
| 编译警告 | 0 |
| 失败项单独重跑 | 通过，0.391 秒 |
| 第二次完整运行 | 809/809，主测试套件 9.178 秒 |

失败项为 [BackgroundResourcePolicyTests.swift:66–69](Tests/DockHarborTests/BackgroundResourcePolicyTests.swift#L66)，PID 1001 扫描两次，首次扫描的 includeFocus 断言失败。真实休眠与主线程调度延迟可能使四次激活跨过 90ms 防抖窗口。已经复现测试不稳定，尚未证明正式程序存在防抖故障。

### 覆盖度

| 防线 | 评价 | 证据与缺口 |
|---|---|---|
| 多窗口切换 | 仅浅层覆盖 | [DockInteractionStateTests](Tests/DockHarborTests/DockInteractionStateTests.swift) 直接调用模型，绕过点击入口，且测试专用激活分支与生产分支不同 |
| 启动器拖拽 | 部分实测锁死 | [LauncherDragStateMachineTests](Tests/DockHarborTests/LauncherDragStateMachineTests.swift) 使用 AppKit 合成事件；动画及取消后全部位置缺断言 |
| 弹窗文件夹布局 | 实测锁死 | [FolderPopupLayoutTests](Tests/DockHarborTests/FolderPopupLayoutTests.swift) 与 [LauncherLayoutTests](Tests/DockHarborTests/LauncherLayoutTests.swift#L669) 覆盖布局、实际视图和滚动 |
| 后台资源与进程清理 | 部分实测锁死 | [BackgroundResourcePolicyTests](Tests/DockHarborTests/BackgroundResourcePolicyTests.swift)、[SubprocessRunnerTests](Tests/DockHarborTests/SubprocessRunnerTests.swift) 覆盖资源策略与真实子进程，防抖测试不稳定 |

### 多窗口点击路径

[DockItem.swift:264](Sources/DockHarbor/Model/DockItem.swift#L264) 将运行中多窗口应用判定为点击打开菜单。[BarContentView+DragAndDrop.swift:268](Sources/DockHarbor/UI/BarContentView+DragAndDrop.swift#L268) 打开菜单后提前返回。[AppDelegate+BarInteraction.swift:35](Sources/DockHarbor/App/AppDelegate+BarInteraction.swift#L35) 为符合条件的应用创建窗口菜单。

测试直接调用 model.press，构造的 DockItem.windowCount 默认为 0。按照本轮指定的契约，主动合并与空间不足自动合并需要分别处理。后者保留窗口选择菜单。

[DockModel.swift:832](Sources/DockHarbor/Model/DockModel.swift#L832) 中存在 appStateOverride 测试分支，动作执行与正式分支分别实现。建议注入系统状态和操作依赖，共用决策与执行路径。

[WindowService.swift:726](Sources/DockHarbor/Services/WindowService.swift#L726) 的回退测试覆盖 AXRaise 成功及 AXMain 回退尝试。实际 [raise](Sources/DockHarbor/Services/WindowService.swift#L773) 在两项 AX 操作失败后仍返回 true，需明确返回语义并补充调用链失败测试。

### 启动器拖拽

- 小于 120ms 快速释放已有合成鼠标事件测试。当前主要检查 lastLandingUsedReflowAnimation，尚未验证实际动画和最终画面。
- 小于 300ms 不合并、超过 300ms 合并已有事件及等待测试。
- 小于 280ms 拖出取消、超过 280ms 锁定后移回已有事件测试。
- [cancelDrag](Sources/DockHarbor/UI/LauncherGridView+Dragging.swift#L604) 的现有测试检查画布高度，需补齐全部 tile frame、alpha、背景高度、预览层与延迟任务清理。

### 弹窗文件夹

0–3 个应用使用 3 列，4–12 使用 4 列，13–24 使用 5 列，25 以上使用 6 列，受可用宽度限制。测试覆盖四角、滚动偏移、窄面板、76% 高度上限及大文件夹内部滚动。实际 Grid 测试验证弹窗不撑高桌面。后续可补滚动到底部后最后一行点击与拖拽命中。

### 后台资源

Badge 和 Progress 无配置时零轮询已有测试，启用媒体追踪会主动轮询，默认关闭。[WindowInfoService](Sources/DockHarbor/Services/WindowInfoService.swift#L199) 的快速激活及单 PID 失效已有测试，建议通过可控时钟稳定验证防抖。

[SubprocessRunner.swift:154](Sources/DockHarbor/Services/SubprocessRunner.swift#L154) 采用 TERM、KILL、waitpid 清理进程组。测试使用真实子进程及延迟标记文件验证后代清理。长期 CLI 托管还需独立设计生命周期。

## 四、最小修复清单

### P1

| 问题 | 最小修复 |
|---|---|
| 普通合并应用点击可能绕过循环 | 区分主动合并和空间不足自动合并，后者保留窗口选择菜单，补真实点击入口测试 |
| 测试与正式激活分支分离 | 统一决策和动作路径，仅注入系统依赖 |
| 防抖测试偶发失败 | 引入可控调度或时钟，保留少量真实时间集成测试 |

### P2

| 问题 | 最小修复 |
|---|---|
| AXRaise 与 AXMain 均失败时仍报告成功 | 区分直接成功、回退成功及失败 |
| 快速拖拽动画断言不足 | 验证实际动画、落点与结束状态 |
| 取消拖拽恢复检查不全 | 检查 tile frame、alpha、背景高度与任务清理 |
| Grid 共享状态过多 | 提取 LauncherDragSession，统一开始、提交、取消和清理 |
| AppDelegate 生命周期集中 | 新增功能使用独立 Controller / Service |
| 拆分文件末尾多余空行 | 清理 git diff --check 报告的格式问题 |

建议先完成多窗口入口、统一激活路径、防抖稳定性，再补齐拖拽和 AX 失败契约。连续运行三次完整测试作为稳定性检查。接入网格插件前收拢拖拽状态，CLI 托管独立建设。

本次未执行长周期压测、Instruments 采样或真实桌面窗口切换。合成事件与自动化测试不代表真实桌面验收。
