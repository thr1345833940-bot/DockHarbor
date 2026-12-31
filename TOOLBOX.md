# Toolbox

完整功能目录、分批实现与验收计划见 [TOOLBOX-ROADMAP.md](TOOLBOX-ROADMAP.md)。

Open the launcher, then choose **Toolbox**. It shares the same top search bar, global
**Pin** button (keeps the panel open across Desktop, All Apps, and Toolbox while copying
parameters or watching output), and unified **`···`** menu (with **Open Tool Configuration
Folder** and **Settings… `⌘,`**). Inside the Toolbox tab, built-in tools render as a macOS
Control Center-style Bento grid supporting `1×1`, `2×1`, and `2×2` card sizes, with an
`ellipsis` options menu, **Edit Layout** drag-and-drop reordering, **`+ Add Tool`** catalog
picker, clean `All / Running` filter, and **`+ Add CLI`** action. The two built-in input tools
require the corresponding macOS permissions. The cleaning lock is temporary, cannot be restored
on relaunch, and always has a mouse-only unlock button. The scroll tool reverses discrete
line-based wheel events and leaves continuous events alone.

## CLI configuration

Add a tool via **`+ Add CLI`** in the Toolbox, or open the local DockHarbor support
directory's `tools/` folder from the top-right **`···`** menu and place a JSON file named
after its ID there. Edits reload automatically. Saving a configuration does not start it. A
running tool keeps its launch arguments until stopped or explicitly restarted. For example:

```json
{
  "schemaVersion": 1,
  "id": "rclone-rcd",
  "title": "Rclone RC",
  "icon": "externaldrive.connected.to.line.below",
  "lifecycle": "service",
  "executable": "rclone",
  "args": ["rcd", "--rc-addr", "127.0.0.1:5572"],
  "persistence": "tiedToApp",
  "readyPattern": "Serving remote control on",
  "timeout": 30,
  "restartPolicy": "never",
  "outputMode": "drawer"
}
```

The three modes are `oneshot` (a bounded command with an exit status), `service`
(a continuously running foreground CLI), and `pty` (a hidden controlling terminal for
line-oriented interactions). Start, stop and restart are serialized by tool ID.
A service can opt into `restartPolicy: "onFailure"`. Three failures within a minute
stop further automatic attempts. A ready pattern is a literal substring; when it
is not found before the configured timeout, the service continues running with a
readiness warning.

Arguments are an array of literal values. Optional fields include `workingDirectory`,
`environment`, and up to four `parameters`, each with an ID, title, kind (`text`,
`select`, `toggle`, or `path`), optional `defaultValue`, `argument` (flag), and
`options` for selection values. A text field default of `$CLIPBOARD` is resolved
when the user starts the command. Use the settings page to synchronize the login
shell PATH or edit it directly.

Logs are in memory and keep the most recent 500 lines / 256 KiB per stream.
A single-command tool can opt into copying stdout to the clipboard on success or
showing an inline completion message. The PTY view supports simple text and Ctrl+C;
it strips terminal escape sequences and does not emulate a full-screen terminal.

## Lifecycle boundaries

Normal application termination stops owned foreground process groups before returning
to macOS. A process that explicitly daemonizes, moves to another session, or is still
inside an uninterruptible kernel operation is outside the normal process-group
contract. After unexpected DockHarbor termination, identity records (PID and start
time) identify a surviving leader, when possible, so the Toolbox can offer Stop.
The record does not reconnect its old pipes or PTY. Detached or cross-login
services and persistent terminal sessions are deferred for a dedicated supervision
implementation.

The launcher and settings view observe only summaries while hidden. Output snapshots
are produced asynchronously on the process queue, avoiding launch or disk I/O on the
main thread. Input event taps, lock timers, and visible-log updates are enabled on demand.

## 原生工具目录与后续准入

当前首发仍只有键盘清洁锁与离散滚轮反转。其余功能先作为候选清单，
逐项验证后再注册，避免为了凑数量扩大常驻资源和系统接口范围。

### 扩展方式

- `ToolboxToolDefinition` 保存稳定 ID、标题、图标、分类、交互形态、搜索关键词、
  出厂上墙默认值、是否支持快捷键及运行时工厂。元信息不启动运行时。
- `ToolboxTool` 协议负责调用、运行状态、选项变更和关闭。同步一键动作执行结束即
  返回 idle；异步动作在结束前保持 busy；持续开关在关闭后归还资源。
- `ToolboxNativeCatalog` 负责按需实例化与释放。设置页、搜索、上墙、排序和已绑定
  快捷键的注册不创建工具运行实例。仅此前明确启用并要求持久恢复的工具可以在启动时
  主动创建，例如滚轮反转；键盘清洁锁始终不恢复。
- 原生工具配置按 ID 存入 `toolbox-settings.json` 的 `nativeOptions`，上墙列表、
  排序和快捷键分别是 `nativePinnedIDs`、`nativeOrder`、`nativeShortcuts`。
  首期旧字段自动迁移。空上墙列表是有效选择，未识别 ID 保留以便后续版本继续使用。
- 无搜索时只显示用户上墙的工具；搜索覆盖全目录，运行中筛选也能看到未上墙的
  活跃工具。隐藏仅改变面板可见性，不停止运行，也不取消明确绑定的快捷键。
  设置页支持拖动把手排序，也提供上下移按钮。原生区高度有限，过多卡片内部滚动，
  保留 CLI 工作台空间。
- 主程序使用既有 Carbon 快捷键注册与录制器。无默认原生工具快捷键，显式配置后
  才注册。系统已知快捷键、现有底栏快捷键和工具间重复绑定均拒绝，无法确认其他
  第三方应用的私有全局快捷键占用情况。键盘锁期间暂停所有 DockHarbor 快捷键。
- 输入工具通过 `ToolboxInputCoordinator` 合并声明，只有启用时才创建 Event Tap；
  有新的声明不能获准时，恢复先前可用配置，恢复也失败则释放受影响工具。键盘锁
  只有一个受管期限，未来清洁屏幕模式复用它即可。
- 新增工具通常只需要一个运行时文件和一条注册项，加上六语言文案及相应测试。
  需要现有 DockHarbor 功能或特殊系统权限的工具使用显式宿主接口；不以单文件行数
  或完全零内存作为硬指标。宿主通过 `ToolboxHostContext` 提供目录和输入权限检查。

### 实施优先级（待后续逐项验收）

| 批次 | 候选 | 审查意见 |
|---|---|---|
| 2A | 防休眠/定时、纯文本剪贴板处理、清除剪贴板 | 优先。防休眠使用 IOPMAssertion 并及时释放。纯文本优先转换剪贴板，自动粘贴作为显式动作。 |
| 2B | 麦克风静音、全部外置盘弹出、立即息屏 | 有条件。音频设备属性并非全部可写；外置盘只处理可安全弹出的外部卷并确认；息屏要验证目标系统行为。 |
| 2C | 隐藏桌面图标、深浅色、显示隐藏文件 | 有条件。仅使用经过验证且可恢复的系统设置通道，不强依赖 Finder 强制重启或覆盖用户原设置。 |
| 3A | 屏幕清洁、全局音频静音、Finder 路径栏、重启 Finder、屏幕取色 | 优先验证公开接口。屏幕清洁复用键盘锁，保留鼠标退出；音频静音取决于设备支持。 |
| 3B | 清空废纸篓、原生 Dock 显隐、截屏选项、低电量模式、显示分辨率 | 复用现有 TrashKit/系统 Dock 控制，不建立第二套状态来源；永久删除仍须确认。分辨率切换需支持超时回退。低电量和截屏设置先验证公开或稳定可恢复入口。 |
| 4 | 蓝牙音频连接、夜览/原彩、音频源切换、番茄钟、IP 速查、空目录/DS_Store 清理 | 蓝牙与夜览/原彩缺少一致的公开控制入口，暂列待技术验证。设备切换、番茄钟按需运行；公网 IP 仅用户主动查询；文件清理保留 CLI 方案或用户明确选择目录，避免扩成垃圾扫描。 |

参考：[One Switch](https://fireball.studio/oneswitch)、
[OnlySwitch](https://github.com/jacklandrin/OnlySwitch)、
[Apple IOPMAssertionCreateWithName](https://developer.apple.com/documentation/iokit/1557134-iopmassertioncreatewithname)、
[Apple NSColorSampler](https://developer.apple.com/documentation/appkit/nscolorsampler)。
这份清单仅作产品能力参考，未导入外部实现代码。CLI 的 detached 与 PTY
跨应用重启仍是独立监督服务的后续课题，参见上文 Lifecycle boundaries。
