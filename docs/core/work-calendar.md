# 工作日历（`WorkCalendar`）

[`WorkCalendar.swift`](../../Packages/IronBowlKit/Sources/IronBowlKit/Calendar/WorkCalendar.swift) 统一管理每周工作日、上下班与午休时间、默认日工时、国家法定节假日缓存以及用户手动调休标记。

## 上下班与默认工时

| 设置键 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `work.weekdays` | `[2, 3, 4, 5, 6]` | `Calendar.weekday`（1=周日，2..6=周一至周五） |
| `work.start` | `"09:00"` | 上班时间 |
| `work.end` | `"18:00"` | 下班时间 |
| `work.lunchMinutes` | `60` | 午休时长（分钟） |
| `work.flexMinutes` | `30` | 弹性时间（分钟），`0` 表示不弹性 |
| `work.offDayOvertimeIncludeLunch` | `true` | 休息日加班超过 4 小时且上午开始时是否计入午休时长 |

- **`defaultWorkHours`**：计算公式为 $\max(0, (\text{下班分钟} - \text{上班分钟} - \text{午休分钟}) / 60)$，默认 8 小时。
- **`workEnd(on:)`**：返回指定日期的正常下班 `Date`（仅含弹性规则顺延，不含加班），专供禅道日志「正常/加班提交拆条分界线」使用。当天有上班打卡记录时按弹性规则顺延（见下节），否则就是 `work.end`。
- **`overtimeHours(on:)` / `setOvertimeHours(_:on:)` / `toggleOvertimeHours(_:on:)` / `adjustOvertimeHours(by:on:)`**：读写、预设切换与增量微调指定日期的计划加班小时数（步进常量 `overtimeStepHours = 0.5`，上限 `maxOvertimeHours = 12`，`<= 0` 时清除），持久化在核心数据库 `dailyOvertime` 表（`core.v4` 迁移），写入后通过 `com.taopaox.ironbowl.holidaysDidChange` 通知跨进程刷新；若当天启用了钉钉同步且尚未取得上班打卡，设置大于 0 的加班时长后会立即自动触发一次当日打卡同步。同时供主菜单栏快捷面板 `MenuOvertimeQuickBar`、侧栏 `TodayDetailPopover`、首页「下班」卡、自定义加班组件 `DSOvertimeEditorView` 与禅道日志页共享使用。
- **`hasActiveWorkSchedule(on:)` / `isOffDayOvertime(on:)` / `offDayOvertimeLunchMinutes(on:)`**：判断当天是否为有效工作/加班安排（正常工作日或已设加班的休息日）及休息日跨午间加班时是否计入午休分钟数（仅在非工作日、加班 `> 4` 小时、开启 `work.offDayOvertimeIncludeLunch` 且上班起点在 13:00 前时计入 `work.lunchMinutes`）。
- **`effectiveWorkEnd(on:)` / `offWorkTimeText(on:)`**：工作日以 `workEnd(on:)` 顺延当日 `overtimeHours(on:)`；非工作日（周末或法定节假日）未设加班时返回 `nil`，设置加班后以 `workStart(on:)`（实际打卡时间或默认 `work.start`）加上加班时长与 `offDayOvertimeLunchMinutes(on:)` 得到实际下班时刻（及格式化文字，跨零点时显示 `次日 HH:mm`），供主工作台侧栏「距下班倒计时」、首页「下班卡」、菜单栏「离下班还有多久」、定时任务 `.beforeWorkEnd` 以及禅道日志手账撕历头使用。
- **`onWorkTimeText(on:)`**：返回当日上班时间文字，有打卡记录时显示实际打卡时间（`HH:mm`），否则显示配置的固定上班时间（`work.start`），供侧栏今日详情弹窗展示。
- **`workStart(on:)`**：工作日按弹性偏移折算后的上班时刻；非工作日若有实际打卡则取打卡时间（向下取整到分钟），否则回退到配置的 `work.start`，侧栏今日详情弹窗、状态栏面板主卡的进度条与休息日加班下班推算以它为起点。
- **`workProgress(on:)`**：计算当前时刻在 `workStart(on:)` 与 `effectiveWorkEnd(on:)` 之间的工作进度比例（`0...1`），供主窗口侧栏 `TodayStatusRow` / `TodayDetailPopover` 与状态栏 `MenuWorkHeroCard` 共用。
- **`scheduleText(on:)`**：上下班说明文字，有上下班卡时为「打卡 08:55–18:06（已下班打卡）」；有上班卡且存在下班推算时为「打卡 08:29 · 17:29 下班（加班 Xh）」；休息日有打卡但未设置加班时长时为「打卡 09:44（休息日，未设置加班时长）」；无打卡工作日为「08:30–17:30」，无打卡休息日为「今天休息」/ 节日名；设置加班后同步顺延下班时间并追加「（加班 Xh）」，用于首页下班卡与设置页。

## 弹性上下班与钉钉考勤

适用于「早到早走、晚到晚走」的弹性工时（例如规定 08:30–17:30、弹性 30 分钟：8:00 到 17:00 走，9:00 到 18:00 走）。

- **弹性偏移 `flexOffset(clockIn:plannedStart:flexMinutes:)`**：上班打卡按分钟计（忽略秒），与 `work.start` 的差值限制在 ±`work.flexMinutes` 内；工作日 `workEnd` / `workStart` 都加上这个偏移，早于最早时间按最早算，晚于最晚时间按最晚算；休息日不套用弹性限制，直接以实际打卡（向下取整到分钟）作为加班计时起点。
- **打卡数据**：上班简表存于 `attendanceClockIn`（`core.v3`），完整上下班打卡与异常状态（`AttendanceRecord`）存于 `attendanceDailyRecord`（`core.v10`），由 `clockIn(on:)`、`clockOut(on:)`、`attendance(on:)`、`actualStayHours(on:)` 与 `attendanceAnomalies(on:now:)` 读取，写入后通过 `com.taopaox.ironbowl.holidaysDidChange` 通知另一个进程重新 `reload()`。
- **钉钉 CLI 读取**：[`DingTalkAttendance.swift`](../../Packages/IronBowlKit/Sources/IronBowlKit/Calendar/DingTalkAttendance.swift) 调用钉钉官方命令行工具 [dws（DingTalk Workspace CLI）](https://github.com/DingTalk-Real-AI/dingtalk-workspace-cli)，全部只读：
  1. `dws auth status --format json` 取当前登录账号的 `user_id`（进程内缓存）；
  2. `dws attendance +check-result --users <userId> --start <日期> --end <日期> --format json`，`parseDayAttendance` 按 `workDate` 归组解析 `OnDuty`（最早有效打卡与 `onDutyResult`）、`OffDuty`（最晚有效打卡与 `offDutyResult`）以及无 `checkType` 的自由打卡记录兜底，支持单日与按最多 7 天分批拉取的 `fetchRangeAttendance` / `syncAttendanceRange(from:to:)`。
- **同步时机 `syncAttendanceIfNeeded(now:)`**：主工作台启动时与每 30 秒的时钟里调用；开启钉钉同步后按三类场景自动查询：
  - **工作日**：未拿到上班打卡且处于「`work.start` − 弹性」到「`effectiveWorkEnd` + 弹性」之间时自动查询；未拿到下班打卡且处于「`effectiveWorkEnd` − 10 分钟」到「`effectiveWorkEnd` + 4 小时」之间时自动查询；普通失败 5 分钟重试，需要用户处理的问题 30 分钟重试并回调 `onAttendanceIssue`。
  - **休息日已设加班**：全天未拿到上班打卡即自动查询；下班卡查询窗口为「`effectiveWorkEnd` − 10 分钟」到「`effectiveWorkEnd` + 4 小时」；重试间隔与 `onAttendanceIssue` 回调同工作日。
  - **休息日未设加班**：白天（6:00–22:00 / 23:00）以低频间隔（15 分钟 / 异常 1 小时）静默检测当日打卡记录，不主动触发 `onAttendanceIssue` 弹窗打扰休息。
  - **自动消卡**：首次同步到今日下班打卡时触发 `onClockOutSynced`，主工作台随即调用 `TaskScheduler.dismissActiveClockOutReminders()` 自动消除桌面上常驻的「下班打卡提醒」卡片。
- **状态**：`isSyncingAttendance`、`attendanceIssue`（`DingTalkAttendanceError?`，成功后清空）、`attendanceError`（其文字描述）、`attendanceLastSync` 供设置页与首页展示。

### 容错

任何同步失败都只记录在 `attendanceIssue`，不写入打卡表，`workEnd` / `workStart` 自动回落到固定的 `work.start` / `work.end`。`DingTalkAttendance.classifyFailure(status:stdout:stderr:)` 解析 dws 失败输出（`{"ok":false,"error":{"type"/"category":…,"message":…}}`，可能在 stdout 或 stderr）并归类：

| `DingTalkAttendanceError` | 触发条件 | 需要用户处理（`needsUserAction`） |
| :--- | :--- | :--- |
| `.missingExecutable` | 登录 shell 找不到 `dws`；配置的路径失效时先自动重新查找，仍找不到则清空 `attendance.dingtalk.path` | 是 |
| `.nodeMissing` | npm 版 dws 是 node 脚本，退出码 127 / `env: node: No such file or directory` | 是 |
| `.notLoggedIn` | `auth status` 返回 `authenticated:false`，或错误 `category == "auth"`、消息含 access token / refresh token / 未登录 等 | 是 |
| `.noPermission` | 消息含 permission / forbidden / 无权限 / 权限不足 | 是 |
| `.network` | 消息含 dial tcp / no such host / connection refused / timeout 等 | 否 |
| `.timedOut` | dws 进程超时（auth 30 秒、考勤查询 45 秒） | 否 |
| `.cliFailed` / `.badOutput` | 其他失败或输出不是 JSON | 否 |

- 失败后清掉缓存的 userId，下次重新执行 `dws auth status` 确认账号。
- 自动同步遇到 `needsUserAction` 的问题时回调 `onAttendanceIssue`（同一天同类问题只回调一次）；主工作台 `AppModel.showAttendanceIssue(_:)` 弹出右上角提醒卡片（`core.attendance.issue`），提供「去安装 / 去登录」「查看设置」「关闭同步」。
- 首页下班卡在这种情况下显示「… · 钉钉同步不可用」。
- `DingTalkAttendance.openSetupInTerminal()` 在临时目录生成 `ironbowl-dws-setup.command` 并用「终端」打开：没装 dws 时先执行 `npm install -g dingtalk-workspace-cli`，再执行 `dws auth login`（扫码 / 浏览器授权需要交互）。设置页「在终端安装并登录」「在终端登录」按钮同样调用它。

| 设置键 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `attendance.dingtalk.enabled` | `false` | 是否通过 dws 自动同步每天的上班打卡 |
| `attendance.dingtalk.path` | `""` | dws 程序路径，留空时用登录 shell `command -v dws` 自动查找并回填 |

设置入口：设置 →「工作时间」页的「弹性时间」行与「钉钉考勤」分区（`WorkTimeSettings` / `DingTalkAttendanceSettings`，位于 [`SettingsView.swift`](../../Apps/IronBowl/SettingsView.swift)）。使用前需安装 `npm install -g dingtalk-workspace-cli` 并在终端执行 `dws auth login` 登录。

## 日期类型判定（`dayInfo(_:)`）

返回 `DayInfo(kind:name:)`，其 `isWorkday` 在 `.workday` 与 `.makeupWorkday` 时为 `true`。判定优先级从高到低：

1. **手动标记（`holidayOverride` 表）**：用户通过 `setOverride(_:isOffDay:note:)` 标为放假或补班（最高优先级）。
2. **法定节假日缓存（`holiday` 表）**：来自第三方数据源的放假（`.holiday`）或调休补班（`.makeupWorkday`）。
3. **常规星期规则**：依据 `work.weekdays` 判断为 `.workday` 或 `.weekend`。

## 节假日数据源与更新策略

| `HolidaySource` (`holiday.source`) | 说明 |
| :--- | :--- |
| `.holidayCNjsDelivr`（默认） | `cdn.jsdelivr.net/gh/NateScarlet/holiday-cn@master/<year>.json` |
| `.holidayCNGitHub` | `raw.githubusercontent.com/NateScarlet/holiday-cn/master/<year>.json` |
| `.timor` | `timor.tech/api/holiday/year/<year>` |
| `.manual` | 仅手动标记，不联网 |

更新频率 `holiday.frequency` 支持 `.yearly`（默认，拉取当年和次年数据，12 月会补查次年）、`.monthly`（超过 30 天刷新）与 `.manualOnly`（仅初次或手动点「立即更新」时拉取）。数据变更后通过 `DistributedNotificationCenter`（`com.taopaox.ironbowl.holidaysDidChange`）通知主工作台与独立版万年历同步刷新。
