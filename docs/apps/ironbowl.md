# 饭碗主工作台应用（`Apps/IronBowl`）

`IronBowl`（Bundle ID：`com.taopaox.ironbowl`，包名 `IronBowl.app`，`Info.plist` 保留与包名一致的英文 `CFBundleName`/`CFBundleDisplayName` 以符合 macOS 本地化校验规则，并开启 `LSHasLocalizedDisplayName = true` 配合 `Apps/IronBowl/{zh-Hans,en}.lproj/InfoPlist.strings` 在访达、程序坞、系统菜单栏及登录项中统一显示为「饭碗」）是集成所有功能插件的 macOS 菜单栏常驻工作台应用。

## 源文件结构

| 文件 | 核心类型 | 职责 |
| :--- | :--- | :--- |
| `IronBowlApp.swift` | `IronBowlApp`, `MainWindowController`, `SettingsWindowController`, `AppDelegate` | 管理 `MainWindowController`（关闭时 `orderOut(nil)` 隐藏保活 `MainView`/`NativePageDeck` 实现状态栏秒开，应用退出时允许关闭）、`SettingsWindowController`、应用菜单命令（含 `⌘K` / `⌘,`）、右侧信息仪表卡及独立万年历菜单栏 Scene，并在应用启动与退出时生命周期管理 `LogoStatusItemController`；关闭主窗口时不退出应用 |
| `AppModel.swift` | `AppModel`, `AppKeys`, `DockMode`, `MenuBarLogoAction` | 持有共享服务（DB/Settings/UserProfile/WorkCalendar/AI/Chat/Web/Reminders/SystemMonitor/Updater/LaunchAtLoginController/CommandPaletteController，含核心页面 `homeID`/`remindersID`）、管理插件启停、菜单栏独立 Logo 点击动作分发（`performMenuBarLogoAction` / `toggleMainWindow`）、网页会话关闭调度（`closeWebSession(id:)`）与 Dock 策略 |
| `CommandPalette.swift` | `CommandPaletteController`, `CommandPalettePanel`, `CommandPaletteView` | 全局 `⌃⌥⌘K`（及应用内 `⌘K`）悬浮命令面板：支持预建小写索引的插件与快捷动作筛选，并以 `60ms` 异步防抖调用 `WorkspaceSearchEngine.searchAsync` 后台检索全库历史记录 |
| `Apps/Shared/AppUpdater.swift` | `AppUpdater`, `AppUpdateSettingsRows` | 封装 Sparkle 2（`SPUStandardUpdaterController`）初始化、KVO 状态同步、置前激活及设置页更新开关行（双应用共享） |
| `MainView.swift` | `MainView`, `NativePageDeck`, `PageDeckContainerView`, `Sidebar`, `SidebarDirectoryHeader`, `SidebarWebPluginRow`, `SidebarStatusDock`, `TodayStatusRow`, `TodayDetailPopover`, `ResourceStatusRow`, `ResourceDetailPopover` | 可平滑滑动收起/展开的左侧栏（顶部将品牌名与版本号并入红绿灯及切换按钮同一标题栏行并紧贴单行紧凑标语、底部接 `⌘K` 命令搜索触发条、包含「今天」「消息提醒」（带未读角标）、未分组插件与可折叠目录子项、插件分组、固定网页、紧凑双行底部状态条 `SidebarStatusDock`（下班倒计时与性能监控，支持点击展开详情/加班/进程管理弹窗与独立开关）及左下角个人资料入口）+ 右侧内容区（原生页面由 `NativePageDeck` 按 LRU 最多缓存 8 页并禁用 `sizingOptions` 切换 `isHidden` 实现零重建切页，主窗口关闭闲置 180 秒后经 `pageDeckTrimToken` 收缩非活跃缓存页，并通过 `\.isPageActive` 通知激活态；飞书/AI 网页插件保持按需挂载以维持 `WebContainerView` 墓碑休眠生命周期） |
| `UserProfileEditor.swift` | `UserProfileAvatarView`, `UserProfileAvatarPicker`, `UserProfileEditorSheet` | 左下角个人资料头像视图、本地图片选择器与点击头像/姓名弹出的资料编辑弹窗（自定义头像/Logo、显示姓名与个人标语） |
| `RemindersView.swift` | `RemindersView`, `ReminderHistoryCard` | 左侧「消息提醒」历史消息中心：展示未读/今日/最近统计指标、全部/未读/已读标签、来源筛选与搜索、按天分组卡片、投递状态与操作记录标记、一键已读、删除清空及快捷跳转关联插件或设置页 |
| `HomeView.swift` | `HomeView` | 首页「今天」T3 Code 风格工作台：顶栏（目录、读写/只读权限与「工作台直连」开关切换、详略选择器、插入卡片）、欢迎区（基于 `UserProfileStore.greeting(for:calendar:)` 展示用户显示姓名与时段问候语、品牌标语及欢迎卡片网格，含一键对话生成日报/周报/月报与盘点今日待办工时快捷胶囊）与底部多模式输入器（支持双选择 AI 提供商与模型、按对话记忆模型，或切到「记日志」） |
| `HomeChatSidebar.swift` | `HomeChatSidebar` | 「今天」页内可平滑滑动收起/展开的多对话列表栏（搜索、置顶、按天分组、运行状态、重命名、Finder 打开目录、删除） |
| `HomeChatTimeline.swift` | `HomeChatTimeline` | 对话时间线、基于 `DSMarkdownView` 的完整 Markdown 渲染、`60ms` 节流流式自动滚动、实时功能卡片与失败重试 |
| `HomeChatActivityView.swift` | `HomeChatActivityView` | 可折叠命令/工具/思考/文件改动输出详情、退出码与原始 JSONL 事件查看器 |
| `HomeChatCards.swift` | `HomeCardCatalog`, `HomeChatCardStrip`, `HomeCardPickerPopover` | 汇总核心卡片与已启用插件 `homeCards`，支持通过 `makeInteractiveChatCard(for:)` 在对话内渲染可操作活卡片与卡片选择器 |
| `MenuBar.swift` | `LogoStatusItemController`, `MenuBarLabel`, `MenuPanel`, `MenuWorkHeroCard`, `MenuOvertimeQuickBar`, `MenuStatusCard`, `MenuShortcutTile` | 独立菜单栏 Logo 状态栏控制器（`NSStatusItem`，右下角渲染未读提醒数字角标，支持左键自定义动作与右键/`⌥+左键` `NSPopover` 快捷面板）、菜单栏右侧透明底双行微缩仪表卡标签（调用 `MenuBarCardRenderer` 且 `showIcon: false`），以及分层卡片式快捷面板（`AppLogo` 品牌图标与日期栏、今日上下班主卡及底部 `MenuOvertimeQuickBar` 快捷加班修改条、概览状态卡片网格与含「今天」「消息提醒」及各启用插件的快捷入口瓷砖，底栏提供「设置」「检查更新」「退出饭碗」） |
| `SettingsView.swift` | `SettingsView` 及各核心设置页 | 左侧搜索、分组导航与底部版本号，右侧各核心设置页（「通用 → 个人资料」配置左下角自定义头像/Logo、显示姓名与个人标语，「通用 → 启动与显示」通过共享 `DSLaunchAtLoginRow` 配置开机自动启动及 `⌃⌥⌘K` 全局命令面板快捷键，「通用 → 菜单栏显示」配置独立 Logo 预览、点击行为与未读角标开关及信息仪表卡条目，「通用 → 数据备份与恢复」支持一键导出/导入 `.zip` 备份包并自动重载全量状态，「外观 → 侧栏底部」通过 `app.sidebar.showOffWork` / `app.sidebar.showResourceMonitor` 独立开关左下角下班时间与性能监控状态条，独立的「关于」页 `AboutSettings` 展示 `AppLogo` 品牌图标、版本信息、复制按钮及 Sparkle 2 软件更新与自动检查/下载开关） |

## 窗口与运行形态

- **`LSUIElement = true`**：默认作为菜单栏应用运行。
- **三种程序坞策略（`DockMode`）**：
  - `.whenWindowOpen`（默认）：主窗口打开时切为 `.regular` 显示在程序坞，关闭后切回 `.accessory` 仅留菜单栏。
  - `.always`：始终在程序坞显示。
  - `.never`：从不在程序坞显示。
- **菜单栏组合与主窗口秒开**：
  - **独立 Logo 状态栏项（`LogoStatusItemController`）**：通过 AppKit `NSStatusItem`（`autosaveName = "IronBowlLogoStatusItem"`）单独将透明底饭碗插画图标 `MenuBarIcon`（`Apps/IronBowl/Assets.xcassets/MenuBarIcon.imageset`）常驻在系统菜单栏，支持按住 `⌘` 独立拖动排序；当 `app.reminders.unreadCount > 0` 且开启「Logo 右下角未读角标」（`app.menuBar.logoShowUnreadBadge`）时，调用 `MenuBarCardRenderer.renderLogoBadgeImage` 在图标右下角绘制带高对比度描边的红色未读数字胶囊（`1`~`99`、`99+`）。左键动作可在「设置 → 通用 → 菜单栏显示」自定义（默认 `MenuBarLogoAction.toggleHome` 打开/收起首页「今天」，另支持打开/收起主窗口、仅打开主窗口并保留当前页面不收起 `showMainWindow`、有未读看提醒/无未读进首页、打开消息提醒、呼出命令面板或弹出快捷面板），右键或 `⌥+左键` 弹出卡片式快捷面板（当左键设为弹出快捷面板时右键切换首页）。
  - **主窗口隐藏保活（`MainWindowController`）**：主窗口由 `MainWindowController` 复用管理；点击关闭按钮或按 `⌘W` 时由 `windowShouldClose` 拦截改为 `orderOut(nil)` 隐藏，保留 `MainView` 与 `NativePageDeck` 首页视图树常驻，下次从状态栏点击直接前置激活实现秒开，同时仍触发 `AppModel.mainWindow(isOpen: false)` 与 `MainView` 的条件挂载以正常暂停 `SystemMonitor`、卸载 `WebContainerView` 调度墓碑休眠并维持 180 秒后裁剪非首页缓存的机制。
  - **右侧信息仪表卡（`MenuBarLabel`）**：采用 `IronBowlKit` 的 `MenuBarCardRenderer`（`showIcon: false`）将用户自定义顺序拼接的 `MenuBarItem`（见 `app.menuBarItems`）离线绘制为 `22pt` 透明底全彩非模板 `NSImage`「双行微缩仪表卡」（无深色背景框，文字与分隔线随系统浅/深色自适应对比度）：`core.offwork`、提醒与定时任务以双行堆叠展示（上行显示 `距下班 · XX%` / 加班紫色 `加班 · XX%`，下行显示中文紧凑倒计时），其余状态以竖线分隔语义色展示；当用户未启用任何信息项时自动从菜单栏隐藏，仅留独立 Logo。「设置 → 通用 → 菜单栏显示」同步提供独立 Logo 预览（含无未读与未读示例）、点击行为配置与信息仪表卡实时预览。
  - 点击主菜单栏图标弹出的 `MenuPanel` 采用灰底白卡分层布局（`DS.groupBackground` + `DS.card`）：顶部展示 `AppLogo` 品牌图标、品牌名、版本胶囊、日期/农历/节假日标签与「工作台」快捷按钮；中部展示今日上下班主卡（`MenuWorkHeroCard`，工作日与已设加班的休息日均展示下班倒计时、进度条、打卡/加班状态与上下班时间；底部内置 `MenuOvertimeQuickBar` 快捷调整今日加班时长，按工作日/休息日自适应预设 `+1h`~`+4h` / `+2h`~`+8h`、提供 `±0.5h` 微调、内联展开 `DSOvertimeEditorView` 输入任意时长并实时刷新倒计时、下班时间、进度条及状态栏微卡）以及最多 4 张已启用插件概览卡片（`MenuStatusCard` 2 列网格）；下方展示「今天」与各已启用插件的快捷入口瓷砖卡（`MenuShortcutTile`，带 `sidebarBadge` 状态圆点），底部提供「设置」与「退出饭碗」。
  - 启用 `CalendarPlugin` 时，可额外在系统菜单栏显示独立的天气/日期/农历/时间图标与月历弹出面板（由 `app.calendarMenuShown` 只读计算属性驱动 `MenuBarExtra(isInserted:)`，避免 SwiftUI 状态回写覆盖设置）；通过 `NSWorkspace.runningApplications` KVO、`DistributedNotificationCenter` 生命周期握手及定时核验，无论先开饭碗还是先开独立版 `IronBowlCalendar`（`com.taopaox.ironbowl.calendar`），主工作台都能自动隐藏内置状态栏日历以避免顶部状态栏出现两个时间组件，且不修改用户的 `calendar.menuBar.enabled` 配置，独立版退出后自动恢复。
  - 两个状态栏 `MenuBarExtra(.window)` 面板均挂载了 `.menuBarPopoverDismissable()`：在 `MenuPanel` 点击「今天」、各插件入口、「设置」或「退出饭碗」，以及在万年历弹层点击离开弹层的操作后，会立即收起弹出面板。
- **主窗口关闭与冷启动清理**：`AppModel.mainWindow(isOpen:)` 会调用 `webSessions.setHostWindowOpen(isOpen)`；关闭主窗口时自动执行 `detachAllDisplays()` 将可见网页标记为后台，并在持续关窗满 `web.tombstone.windowCloseSeconds`（默认 `60` 秒）后自动休眠可休眠网页（期间重开主窗口自动取消），同时若持续关闭闲置满 `180` 秒会递增 `pageDeckTrimToken` 触发 `NativePageDeck` 保留首页与当前页并释放其余非活跃原生缓存页；冷启动恢复上一次网页插件时通过 `webSessions.armColdLaunchDeferral()` 默认先以墓碑待唤醒态挂载，避免开机即拉起 `WebKit.WebContent` 进程。
- **侧栏底部紧凑状态条（`SidebarStatusDock`）**：将下班时间与性能监控整合为侧栏左下角单张紧凑细边框容器，支持在「设置 → 外观 → 侧栏底部」或状态条右键菜单中独立控制显示/隐藏（`app.sidebar.showOffWork` / `app.sidebar.showResourceMonitor`，两者均隐藏时不占用任何高度）：
  - **下班状态行（`TodayStatusRow`）**：工作日及已设加班的休息日以紧凑双微行展示主行（`距下班 X小时Y分` / `已下班` / `已下班打卡` + 进度百分比或加班胶囊 `+Xh`）与打卡副行（左侧显示钉钉打卡状态与上班打卡时间，如 `已打卡 HH:mm` / `未打卡` / `同步异常` / `同步打卡中…` 或配置上班时间，右侧显示实际下班打卡时间 `下班 HH:mm`、预计下班时刻或 `未打下班卡`），并在行底叠加 `2pt` 极细工作进度线；休息日未设加班时保留单行紧凑样式；点击打开 `TodayDetailPopover` 查看上下班时刻、打卡标签、同步今日钉钉打卡并内嵌 `DSOvertimeEditorView` 快捷或自定义设置今日加班时长。
  - **性能监控行（`ResourceStatusRow`）**：单行紧凑展示 CPU 百分比与内存占用（`SystemResourceFormat.memoryCompact`），右侧胶囊一键切换「系统」（整机）与「饭碗」（自身及子进程/活跃网页）视角；点击打开 `ResourceDetailPopover` 查看系统与饭碗双视角并排概览、逐进程内存/CPU 明细、按内存或 CPU 排序，并一键休眠后台网页或单行立即休眠/关闭任意网页进程释放内存；采样通过 `.task(id: isVisible)` 在侧栏展开可见且开启显示时定时执行（收起侧栏、关窗或隐藏监控时自动停止，恢复显示时重新启动）。
- **侧栏已打开网页管理**：侧栏中的固定网页（`PinnedSidebarRow`）与打开了主页的网页插件行（`SidebarDirectoryHeader` / `SidebarWebPluginRow`）在运行中显示绿色状态圆点、休眠时显示 `moon.zzz`，悬停 `...` 菜单或右键菜单提供「立即休眠」「设为免休眠」「关闭网页」等操作以随时释放内存；目录插件在新增固定子项时若原处于折叠态会自动展开。
- **左下角个人资料（`UserProfileStore` / `UserProfileEditorSheet`）**：左侧栏底栏支持自定义显示姓名（留空时回退系统 `NSFullUserName()` 或「我」，同步用于首页「今天」欢迎区问候语 `UserProfileStore.greeting(for:calendar:)`）、个人标语（非空时展示在姓名下方，不影响顶部官方品牌标语）以及自定义头像/Logo（本地图片经归一化为 PNG 存于 `~/Library/Application Support/IronBowl/user-avatars/`，未设置时显示默认 `AppLogo`）；点击左下角个人资料区可直接弹出编辑弹窗，也可在「设置 → 通用 → 个人资料」中修改或恢复默认。
- **版本展示与自动更新**：通过 `IronBowlKit` 的 `AppVersionInfo` 与 `Bundle` 扩展（`displayVersion` / `fullVersion`）在侧栏顶部「饭碗」旁、菜单栏面板顶部、设置窗口左侧栏底部以及「关于」设置页中展示当前版本号（支持一键复制）；并通过 `AppUpdater` 接入 Sparkle 2（`SUFeedURL` 指向 `appcast-ironbowl.xml`，配 `SUPublicEDKey` Ed25519 公钥校验），在应用菜单「检查更新…」、菜单栏面板底栏「检查更新」与「设置 → 关于」提供手动检查及自动检查/自动下载开关。
- **全局品牌标语**：通过 `AppBrand.slogan`（及窄栏双行版 `AppBrand.twoLineSlogan`）与无框衬线 `DSSloganView` 在主窗口左侧栏顶部（紧贴并入红绿灯标题栏行的品牌名与版本胶囊下方，使用单行紧凑 `DSSloganView(style: .compact)`）、首页「今天」欢迎区主标题下方与对话输入区底部、菜单栏快捷面板顶部、收起侧栏时的万年历页头、手账（日报/周报/月报）桌面底部落款与未配置/即将推出页面、设置窗口左侧栏底部、「关于」设置页品牌卡以及 macOS 原生「关于饭碗」面板中统一展示「先把饭碗端稳，再慢慢加菜，不烧心。」。
