import AppKit
import Foundation
import Observation

public enum SchedulerKeys {
    public static let seededIDs = SettingKey<[String]>("scheduler.seededIDs", default: [])
}

/// 定时任务调度判定结果。
public nonisolated enum DueDecision: Sendable, Equatable {
    case notDue
    case advanceOnly(nextRunAt: Date)
    case fire(trigger: TaskTrigger, scheduledFor: Date, slotKey: String, nextRunAt: Date?)
}

/// 健康节律提醒预设类型。
public nonisolated enum HealthReminderPresetKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case water
    case stretch
    case eyeCare
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .water: "喝水补水"
        case .stretch: "站立拉伸"
        case .eyeCare: "护眼远眺"
        case .custom: "自定义健康提醒"
        }
    }

    public var taskName: String {
        switch self {
        case .water: "喝水提醒"
        case .stretch: "站立拉伸"
        case .eyeCare: "护眼远眺"
        case .custom: "健康提醒"
        }
    }

    public var systemImage: String {
        switch self {
        case .water: "drop.fill"
        case .stretch: "figure.walk"
        case .eyeCare: "eye"
        case .custom: "heart.circle.fill"
        }
    }

    public var defaultIntervalMinutes: Int {
        switch self {
        case .water: 60
        case .stretch: 90
        case .eyeCare: 45
        case .custom: 60
        }
    }

    public var defaultTitle: String {
        switch self {
        case .water: "喝水时间"
        case .stretch: "站起来拉伸一下"
        case .eyeCare: "远眺护眼 20 秒"
        case .custom: "健康休息一下"
        }
    }

    public var defaultMessage: String {
        switch self {
        case .water: "工作 1 小时啦，喝几口温水润润嗓子，顺便活动下肩颈。"
        case .stretch: "久坐辛苦了，站起来走动 2 分钟、伸个懒腰放松腰背。"
        case .eyeCare: "视线离开屏幕，看看窗外 6 米以外的远景 20 秒，眨眨眼缓解干涩。"
        case .custom: "工作再忙也别忘了照顾身体，短暂休息一下吧。"
        }
    }

    public var builtinTaskID: String {
        switch self {
        case .water: TaskScheduler.defaultHealthWaterTaskID
        case .stretch: TaskScheduler.defaultHealthStretchTaskID
        case .eyeCare: TaskScheduler.defaultHealthEyeCareTaskID
        case .custom: UUID().uuidString
        }
    }

    public static var builtinPresets: [HealthReminderPresetKind] {
        [.water, .stretch, .eyeCare]
    }

    public func makeDefaultTask(isEnabled: Bool = false) -> ScheduledTask {
        ScheduledTask(
            id: builtinTaskID,
            name: taskName,
            actionID: TaskScheduler.coreHealthReminderActionID,
            isEnabled: isEnabled,
            schedule: TaskSchedule(kind: .interval, intervalMinutes: defaultIntervalMinutes),
            misfirePolicy: .skip,
            notifyPolicy: .onSuccessAndFailure,
            notifyStyle: .cornerCard,
            parameters: [
                "presetKind": rawValue,
                "title": defaultTitle,
                "message": defaultMessage,
                "onlyDuringWorkHours": "true",
                "skipWhenClockedOut": "true",
                "skipDuringMeeting": "true",
                "snoozeMinutes": "10",
            ]
        )
    }
}

/// 健康提醒静默跳过原因。
public nonisolated enum HealthReminderQuietReason: Sendable, Equatable {
    case nonWorkday(label: String)
    case clockedOut(at: Date)
    case outsideWorkHours(detail: String)
    case inMeeting(title: String, endDate: Date)

    public var shortBadge: String {
        switch self {
        case .nonWorkday: "休息日"
        case .clockedOut: "已打下班卡"
        case .outsideWorkHours: "非工作时段"
        case .inMeeting: "会议中"
        }
    }

    public var summaryText: String {
        switch self {
        case .nonWorkday(let label):
            "当前为\(label)且未安排加班，已自动静默"
        case .clockedOut(let at):
            "已检测到下班打卡（\(WorkCalendar.hmText(at))），已自动静默"
        case .outsideWorkHours(let detail):
            "\(detail)，已自动静默"
        case .inMeeting(let title, let endDate):
            "当前正在进行会议《\(title)》（至 \(WorkCalendar.hmText(endDate))），已自动静默"
        }
    }
}

/// 健康提醒智能静默选项。
public nonisolated struct HealthQuietOptions: Sendable, Equatable {
    public var onlyDuringWorkHours: Bool
    public var skipWhenClockedOut: Bool
    public var skipDuringMeeting: Bool

    public init(
        onlyDuringWorkHours: Bool = true,
        skipWhenClockedOut: Bool = true,
        skipDuringMeeting: Bool = true
    ) {
        self.onlyDuringWorkHours = onlyDuringWorkHours
        self.skipWhenClockedOut = skipWhenClockedOut
        self.skipDuringMeeting = skipDuringMeeting
    }
}

/// 通用定时任务调度引擎（仅主工作台启动，独立版应用不启动定时器）。
@Observable
public final class TaskScheduler {
    public nonisolated static let coreReminderActionID = "core.reminder"
    public nonisolated static let coreClockOutReminderActionID = "core.clockOutReminder"
    public nonisolated static let coreHealthReminderActionID = "core.healthReminder"
    public nonisolated static let coreShellActionID = "core.shell"
    public nonisolated static let defaultClockOutReminderTaskID = "builtin.core.clockOutReminder"
    public nonisolated static let defaultHealthWaterTaskID = "builtin.core.health.water"
    public nonisolated static let defaultHealthStretchTaskID = "builtin.core.health.stretch"
    public nonisolated static let defaultHealthEyeCareTaskID = "builtin.core.health.eyeCare"
    public nonisolated static let schedulerPluginID = "scheduler"

    /// 勾选「常驻不消失」时，若原本设为系统通知，强制改用右上角浮动卡片以确保不点不消失。
    public nonisolated static func resolveClockOutStyle(configured: ReminderStyle, keepVisible: Bool) -> ReminderStyle {
        (keepVisible && configured == .system) ? .cornerCard : configured
    }

    public nonisolated static func clockOutReminderID(for taskID: String) -> String {
        "scheduler.clockout.\(taskID)"
    }

    public nonisolated static func healthReminderID(for taskID: String) -> String {
        "scheduler.health.\(taskID)"
    }

    private struct ClockOutSession {
        let sessionDate: Date
        let workEnd: Date
        let offWorkText: String
    }

    private struct ActiveClockOutContext {
        let taskID: String
        let title: String
        let customMessage: String
        let keepVisible: Bool
        let snoozeMinutes: Int
        let configuredStyle: ReminderStyle
        var targetWorkEnd: Date?
        var lastMessage: String
    }

    @ObservationIgnored private let store: TaskSchedulerStore
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let workCalendar: WorkCalendar
    @ObservationIgnored private let reminders: ReminderCenter
    @ObservationIgnored private let openPlugin: (String) -> Void
    @ObservationIgnored private let openSettings: (String?) -> Void
    @ObservationIgnored private let openOvertimeEditor: (() -> Void)?
    @ObservationIgnored private let ongoingMeetingProvider: (@MainActor (Date) -> MeetingEvent?)?

    @ObservationIgnored nonisolated(unsafe) private var timer: Timer?
    @ObservationIgnored nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var snoozeTimers: [String: Timer] = [:]
    @ObservationIgnored private var activeClockOutContexts: [String: ActiveClockOutContext] = [:]
    @ObservationIgnored private var actionsByID: [String: ScheduledTaskAction] = [:]

    public private(set) var tasks: [ScheduledTask] = []
    public private(set) var recentRuns: [ScheduledTaskRun] = []
    public private(set) var runningTaskIDs: Set<String> = []
    public private(set) var registeredActions: [ScheduledTaskAction] = []
    public private(set) var isStarted = false

    /// 到点后在此宽限秒数内视为正常准点触发，超出则按 misfirePolicy 判断是否补执行。
    public nonisolated static let onTimeGraceSeconds: TimeInterval = 120

    public init(
        database: AppDatabase,
        settings: SettingsStore,
        workCalendar: WorkCalendar,
        reminders: ReminderCenter,
        openPlugin: @escaping (String) -> Void = { _ in },
        openSettings: @escaping (String?) -> Void = { _ in },
        openOvertimeEditor: (() -> Void)? = nil,
        ongoingMeetingProvider: (@MainActor (Date) -> MeetingEvent?)? = nil
    ) {
        self.store = TaskSchedulerStore(db: database)
        self.settings = settings
        self.workCalendar = workCalendar
        self.reminders = reminders
        self.openPlugin = openPlugin
        self.openSettings = openSettings
        self.openOvertimeEditor = openOvertimeEditor
        self.ongoingMeetingProvider = ongoingMeetingProvider

        store.markInterruptedRunsFailed(at: Date())
        tasks = store.allTasks()
        recentRuns = store.recentRuns(limit: 200)
        registerBuiltInActions()
    }

    deinit {
        timer?.invalidate()
        for snoozeTimer in snoozeTimers.values {
            snoozeTimer.invalidate()
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    // MARK: - 生命周期

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        let now = Date()
        ensureNextRunsInitialized(now: now)

        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 3

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }

        Task { @MainActor [weak self] in
            self?.tick()
        }
    }

    public func stop() {
        isStarted = false
        timer?.invalidate()
        timer = nil
        for snoozeTimer in snoozeTimers.values {
            snoozeTimer.invalidate()
        }
        snoozeTimers.removeAll()
        activeClockOutContexts.removeAll()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    // MARK: - 动作注册与内置默认任务

    public func register(action: ScheduledTaskAction) {
        actionsByID[action.id] = action
        rebuildRegisteredActionsList()
    }

    public func unregister(actionID: String) {
        actionsByID.removeValue(forKey: actionID)
        rebuildRegisteredActionsList()
    }

    public func action(id: String) -> ScheduledTaskAction? {
        actionsByID[id]
    }

    /// 首次安装或升级引入某内置默认任务时写入数据库；若用户之后手动删除，不会再自动重建。
    public func seedDefaultTaskIfNeeded(
        _ makeTask: () -> ScheduledTask,
        seedID: String,
        now: Date = Date()
    ) {
        var seeded = settings[SchedulerKeys.seededIDs]
        guard !seeded.contains(seedID) else { return }

        var task = makeTask()
        if !tasks.contains(where: { $0.id == task.id }) && store.task(id: task.id) == nil {
            if task.isEnabled {
                task.nextRunAt = task.schedule.nextRun(after: now, workCalendar: workCalendar)
            } else {
                task.nextRunAt = nil
            }
            task.createdAt = now
            task.updatedAt = now
            store.saveTask(task)
            tasks = store.allTasks()
        }

        seeded.append(seedID)
        settings[SchedulerKeys.seededIDs] = seeded
    }

    private func rebuildRegisteredActionsList() {
        registeredActions = actionsByID.values.sorted { lhs, rhs in
            let lIsCore = lhs.id.hasPrefix("core.")
            let rIsCore = rhs.id.hasPrefix("core.")
            if lIsCore != rIsCore { return !lIsCore }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private func registerBuiltInActions() {
        register(action: ScheduledTaskAction(
            id: Self.coreReminderActionID,
            title: "定时桌面提醒",
            subtitle: "到点弹出自定义标题与内容的桌面提醒卡片或系统通知。",
            pluginID: nil,
            systemImage: "bell.badge",
            defaultName: "定时提醒",
            parameterSpecs: [
                ScheduledActionParameterSpec(
                    key: "title",
                    title: "提醒标题",
                    description: nil,
                    kind: .text(placeholder: "例如：站起来喝水休息一下"),
                    defaultValue: "定时提醒"
                ),
                ScheduledActionParameterSpec(
                    key: "message",
                    title: "提醒内容",
                    description: nil,
                    kind: .multiline(placeholder: "输入提醒正文内容"),
                    defaultValue: "到点啦，别忘了处理计划事项。"
                ),
            ]
        ) { [weak self] ctx in
            let title = ctx.string("title", default: ctx.task.name).trimmingCharacters(in: .whitespacesAndNewlines)
            let message = ctx.string("message", default: "到点啦").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = title.isEmpty ? ctx.task.name : title
            let fallbackMessage = ctx.task.schedule.kind == .beforeWorkEnd
                ? "已到达\(ctx.task.schedule.summaryText)"
                : "已到达计划时间 \(ctx.task.schedule.timeText)"
            let resolvedMessage = message.isEmpty ? fallbackMessage : message
            let content = ReminderContent(
                id: "scheduler.task.\(ctx.task.id)",
                title: resolvedTitle,
                message: resolvedMessage,
                systemImage: "bell.badge",
                source: .scheduler,
                targetPluginID: Self.schedulerPluginID,
                isPersistent: ctx.task.notifyStyle != .system,
                actions: [
                    ReminderAction(id: "ok", title: "知道了", isPrimary: true) {},
                ]
            )
            self?.reminders.show(content, style: ctx.task.notifyStyle)
            return .succeeded(
                summary: "已发送桌面提醒：\(resolvedTitle)",
                detail: resolvedMessage,
                shouldNotifyOverride: false
            )
        })

        register(action: ScheduledTaskAction(
            id: Self.coreClockOutReminderActionID,
            title: "下班打卡提醒",
            subtitle: "到点弹出常驻桌面的下班打卡提醒卡片，支持「已打卡」「我要加班」与稍后提醒；设置加班后自动关闭旧提醒并按新下班时间重排。",
            pluginID: nil,
            systemImage: "clock.badge.exclamationmark",
            defaultName: "打卡提醒",
            parameterSpecs: [
                ScheduledActionParameterSpec(
                    key: "title",
                    title: "提醒标题",
                    description: nil,
                    kind: .text(placeholder: "例如：下班打卡提醒"),
                    defaultValue: "下班打卡提醒"
                ),
                ScheduledActionParameterSpec(
                    key: "message",
                    title: "自定义提醒内容",
                    description: "留空时自动显示今日实际下班时间与剩余分钟。",
                    kind: .multiline(placeholder: "留空自动计算，例如：快到下班时间了，记得打卡。"),
                    defaultValue: ""
                ),
                ScheduledActionParameterSpec(
                    key: "keepVisible",
                    title: "常驻不消失",
                    description: "开启后强制使用桌面浮动卡片或中央弹框，点击按钮前不会自动消失。",
                    kind: .bool,
                    defaultValue: "true"
                ),
                ScheduledActionParameterSpec(
                    key: "snoozeMinutes",
                    title: "稍后提醒间隔",
                    description: "点击「稍后提醒」后再次弹窗等待的分钟数。",
                    kind: .int(min: 1, max: 30, step: 1, unit: "分钟"),
                    defaultValue: "5"
                ),
            ]
        ) { [weak self] ctx in
            guard let self else {
                return .failed(summary: "调度器不可用", detail: "TaskScheduler 已释放。")
            }
            let rawTitle = ctx.string("title", default: ctx.task.name).trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = rawTitle.isEmpty ? ctx.task.name : rawTitle
            let customMessage = ctx.string("message")
            let keepVisible = ctx.bool("keepVisible", default: true)
            let snoozeMinutes = min(30, max(1, ctx.int("snoozeMinutes", default: 5)))

            self.cancelSnoozeReminder(taskID: ctx.task.id)
            let resolvedMessage = self.presentClockOutReminder(
                taskID: ctx.task.id,
                title: resolvedTitle,
                customMessage: customMessage,
                keepVisible: keepVisible,
                snoozeMinutes: snoozeMinutes,
                configuredStyle: ctx.task.notifyStyle,
                now: ctx.now
            )
            return .succeeded(
                summary: "已弹出打卡提醒：\(resolvedTitle)",
                detail: resolvedMessage,
                shouldNotifyOverride: false
            )
        })

        register(action: ScheduledTaskAction(
            id: Self.coreHealthReminderActionID,
            title: "智能健康提醒",
            subtitle: "定时提醒喝水、站立拉伸或远眺护眼；自动感知会议中、非工作日及下班打卡状态，不打扰休息与开会。",
            pluginID: nil,
            systemImage: "heart.text.square",
            defaultName: "健康提醒",
            parameterSpecs: [
                ScheduledActionParameterSpec(
                    key: "presetKind",
                    title: "健康预设",
                    description: "切换预设时会自动填充推荐标题、文案与默认间隔。",
                    kind: .choice(HealthReminderPresetKind.allCases.map {
                        ScheduledActionParameterSpec.Choice(
                            value: $0.rawValue,
                            title: $0.displayName,
                            subtitle: $0 == .custom ? nil : "推荐每 \($0.defaultIntervalMinutes) 分钟"
                        )
                    }),
                    defaultValue: HealthReminderPresetKind.water.rawValue
                ),
                ScheduledActionParameterSpec(
                    key: "title",
                    title: "提醒标题",
                    description: nil,
                    kind: .text(placeholder: "例如：喝水时间"),
                    defaultValue: HealthReminderPresetKind.water.defaultTitle
                ),
                ScheduledActionParameterSpec(
                    key: "message",
                    title: "提醒内容",
                    description: nil,
                    kind: .multiline(placeholder: "输入健康休息建议"),
                    defaultValue: HealthReminderPresetKind.water.defaultMessage
                ),
                ScheduledActionParameterSpec(
                    key: "onlyDuringWorkHours",
                    title: "仅工作时段提醒",
                    description: "非工作日（未设加班）以及上班前、下班后自动静默不打扰。",
                    kind: .bool,
                    defaultValue: "true"
                ),
                ScheduledActionParameterSpec(
                    key: "skipWhenClockedOut",
                    title: "已打下班卡后静默",
                    description: "检测到今日钉钉已打下班卡后自动跳过并关闭已有提醒。",
                    kind: .bool,
                    defaultValue: "true"
                ),
                ScheduledActionParameterSpec(
                    key: "skipDuringMeeting",
                    title: "开会中自动静默",
                    description: "结合万年历同步的系统/钉钉会议日程，开会期间不尴尬弹窗。",
                    kind: .bool,
                    defaultValue: "true"
                ),
                ScheduledActionParameterSpec(
                    key: "snoozeMinutes",
                    title: "稍后提醒间隔",
                    description: "点击「N 分钟后」延后提醒，到点前若进入会议或已下班会自动取消。",
                    kind: .int(min: 5, max: 30, step: 5, unit: "分钟"),
                    defaultValue: "10"
                ),
            ]
        ) { [weak self] ctx in
            guard let self else {
                return .failed(summary: "调度器不可用", detail: "TaskScheduler 已释放。")
            }
            let presetKind = HealthReminderPresetKind(rawValue: ctx.string("presetKind")) ?? .water
            let rawTitle = ctx.string("title", default: presetKind.defaultTitle).trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = rawTitle.isEmpty ? (ctx.task.name.isEmpty ? presetKind.defaultTitle : ctx.task.name) : rawTitle
            let rawMessage = ctx.string("message", default: presetKind.defaultMessage).trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedMessage = rawMessage.isEmpty ? presetKind.defaultMessage : rawMessage
            let options = HealthQuietOptions(
                onlyDuringWorkHours: ctx.bool("onlyDuringWorkHours", default: true),
                skipWhenClockedOut: ctx.bool("skipWhenClockedOut", default: true),
                skipDuringMeeting: ctx.bool("skipDuringMeeting", default: true)
            )
            let snoozeMinutes = min(30, max(5, ctx.int("snoozeMinutes", default: 10)))

            let quietReason = self.evaluateHealthQuietReason(at: ctx.now, options: options)
            if ctx.trigger != .manual, let quietReason {
                self.cancelSnoozeReminder(taskID: ctx.task.id)
                self.reminders.dismiss(id: Self.healthReminderID(for: ctx.task.id))
                return .skipped(
                    summary: quietReason.summaryText,
                    detail: "触发规则：\(ctx.task.schedule.summaryText)\n静默原因：\(quietReason.summaryText)",
                    shouldNotifyOverride: false
                )
            }

            self.cancelSnoozeReminder(taskID: ctx.task.id)
            self.presentHealthReminder(
                taskID: ctx.task.id,
                presetKind: presetKind,
                title: resolvedTitle,
                message: resolvedMessage,
                options: options,
                snoozeMinutes: snoozeMinutes,
                style: ctx.task.notifyStyle
            )
            var detail = resolvedMessage
            if ctx.trigger == .manual, let quietReason {
                detail += "\n\n（手动试跑已强制预览；当前实际处于「\(quietReason.summaryText)」，自动定时触发时将自动静默。）"
            }
            return .succeeded(
                summary: "已发送健康提醒：\(resolvedTitle)",
                detail: detail,
                shouldNotifyOverride: false
            )
        })

        register(action: ScheduledTaskAction(
            id: Self.coreShellActionID,
            title: "执行终端命令",
            subtitle: "通过 zsh 登录环境运行本地脚本或命令，并记录输出与退出码。",
            pluginID: nil,
            systemImage: "terminal",
            defaultName: "定时脚本",
            parameterSpecs: [
                ScheduledActionParameterSpec(
                    key: "command",
                    title: "Shell 命令",
                    description: "使用 /bin/zsh -lc 执行。",
                    kind: .multiline(placeholder: "例如：echo \"hello\" && date"),
                    defaultValue: ""
                ),
                ScheduledActionParameterSpec(
                    key: "workingDirectory",
                    title: "工作目录",
                    description: "留空则使用默认目录。",
                    kind: .text(placeholder: "可选，如 /Users/yxhc/huanwei"),
                    defaultValue: ""
                ),
                ScheduledActionParameterSpec(
                    key: "timeoutSeconds",
                    title: "超时时长",
                    description: nil,
                    kind: .int(min: 5, max: 600, step: 5, unit: "秒"),
                    defaultValue: "60"
                ),
            ]
        ) { ctx in
            let command = ctx.string("command").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else {
                return .failed(summary: "命令为空，无法执行", detail: "请在任务参数中填写需要执行的 Shell 命令。")
            }
            let rawCwd = ctx.string("workingDirectory").trimmingCharacters(in: .whitespacesAndNewlines)
            let cwdURL: URL?
            if !rawCwd.isEmpty {
                let expanded = (rawCwd as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else {
                    return .failed(summary: "工作目录不存在", detail: "找不到目录：\(expanded)")
                }
                cwdURL = URL(fileURLWithPath: expanded)
            } else {
                cwdURL = nil
            }
            let timeout = TimeInterval(min(600, max(5, ctx.int("timeoutSeconds", default: 60))))
            do {
                let result = try await Shell.run("/bin/zsh", ["-lc", command], cwd: cwdURL, timeout: timeout)
                let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                var parts: [String] = ["退出码：\(result.status) · 耗时 \(String(format: "%.1f", result.duration)) 秒"]
                if !stdout.isEmpty { parts.append("标准输出：\n\(stdout.prefix(2000))") }
                if !stderr.isEmpty { parts.append("标准错误：\n\(stderr.prefix(1500))") }
                let detail = parts.joined(separator: "\n\n")
                if result.status == 0 {
                    let firstLine = stdout.split(separator: "\n").first.map(String.init)
                    let summary = firstLine.map { "命令执行成功：\($0.prefix(60))" } ?? "命令执行成功（耗时 \(String(format: "%.1f", result.duration)) 秒）"
                    return .succeeded(summary: summary, detail: detail)
                }
                return .failed(summary: "命令退出码 \(result.status)", detail: detail)
            } catch {
                return .failed(summary: "命令执行出错：\(error.localizedDescription)", detail: error.localizedDescription)
            }
        })
    }

    private func activeClockOutSession(at now: Date, calendar: Calendar = .current) -> ClockOutSession? {
        let startOfToday = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday),
           workCalendar.hasActiveWorkSchedule(on: yesterday),
           let yEnd = workCalendar.effectiveWorkEnd(on: yesterday),
           calendar.isDate(yEnd, inSameDayAs: now) {
            let stillInYesterdayWindow = now <= yEnd.addingTimeInterval(4 * 3600)
            let todayHasSchedule = workCalendar.hasActiveWorkSchedule(on: now)
            if stillInYesterdayWindow || !todayHasSchedule {
                let text = calendar.isDate(yEnd, inSameDayAs: now)
                    ? WorkCalendar.hmText(yEnd)
                    : "次日 \(WorkCalendar.hmText(yEnd))"
                return ClockOutSession(sessionDate: yesterday, workEnd: yEnd, offWorkText: text)
            }
        }
        if workCalendar.hasActiveWorkSchedule(on: now),
           let end = workCalendar.effectiveWorkEnd(on: now) {
            let text = calendar.isDate(end, inSameDayAs: now)
                ? WorkCalendar.hmText(end)
                : "次日 \(WorkCalendar.hmText(end))"
            return ClockOutSession(sessionDate: now, workEnd: end, offWorkText: text)
        }
        return nil
    }

    private func buildClockOutMessage(customMessage: String, now: Date) -> String {
        let trimmed = customMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let session = activeClockOutSession(at: now) {
            let remainingMinutes = Int(ceil(session.workEnd.timeIntervalSince(now) / 60))
            let isOvertime = workCalendar.overtimeHours(on: session.sessionDate) > 0
            if remainingMinutes > 0 {
                return isOvertime
                    ? "距离今日加班下班（\(session.offWorkText)）还有约 \(remainingMinutes) 分钟，请记得下班打卡。"
                    : "距离今日下班（\(session.offWorkText)）还有约 \(remainingMinutes) 分钟，请记得下班打卡。"
            }
            return isOvertime
                ? "已到今日加班下班时间（\(session.offWorkText)），别忘了下班打卡！"
                : "已到今日下班时间（\(session.offWorkText)），别忘了下班打卡！"
        }
        return "快到下班时间了，请记得下班打卡。"
    }

    func makeClockOutReminderContent(
        taskID: String,
        title: String,
        customMessage: String,
        resolvedMessage: String,
        keepVisible: Bool,
        snoozeMinutes: Int,
        configuredStyle: ReminderStyle
    ) -> ReminderContent {
        let resolvedStyle = Self.resolveClockOutStyle(configured: configuredStyle, keepVisible: keepVisible)
        var actions: [ReminderAction] = [
            ReminderAction(id: "snooze", title: "\(snoozeMinutes) 分钟后") { [weak self] in
                self?.scheduleSnoozeReminder(taskID: taskID, minutes: snoozeMinutes) { [weak self] in
                    guard let self else { return }
                    let current = Date()
                    if let session = self.activeClockOutSession(at: current),
                       self.workCalendar.clockOut(on: session.sessionDate) != nil {
                        self.activeClockOutContexts.removeValue(forKey: taskID)
                        return
                    }
                    _ = self.presentClockOutReminder(
                        taskID: taskID,
                        title: title,
                        customMessage: customMessage,
                        keepVisible: keepVisible,
                        snoozeMinutes: snoozeMinutes,
                        configuredStyle: configuredStyle,
                        now: current
                    )
                }
            },
        ]
        if openOvertimeEditor != nil {
            actions.append(
                ReminderAction(id: "overtime", title: "我要加班") { [weak self] in
                    self?.cancelSnoozeReminder(taskID: taskID)
                    self?.activeClockOutContexts.removeValue(forKey: taskID)
                    self?.openOvertimeEditor?()
                }
            )
        }
        actions.append(
            ReminderAction(id: "done", title: "已打卡", isPrimary: true) { [weak self] in
                self?.cancelSnoozeReminder(taskID: taskID)
                self?.activeClockOutContexts.removeValue(forKey: taskID)
            }
        )
        return ReminderContent(
            id: Self.clockOutReminderID(for: taskID),
            title: title,
            message: resolvedMessage,
            systemImage: "clock.badge.exclamationmark",
            source: .scheduler,
            targetPluginID: Self.schedulerPluginID,
            isPersistent: resolvedStyle != .system,
            actions: actions
        )
    }

    private func presentClockOutReminder(
        taskID: String,
        title: String,
        customMessage: String,
        keepVisible: Bool,
        snoozeMinutes: Int,
        configuredStyle: ReminderStyle,
        now: Date = Date()
    ) -> String {
        let resolvedMessage = buildClockOutMessage(customMessage: customMessage, now: now)
        let resolvedStyle = Self.resolveClockOutStyle(configured: configuredStyle, keepVisible: keepVisible)
        let content = makeClockOutReminderContent(
            taskID: taskID,
            title: title,
            customMessage: customMessage,
            resolvedMessage: resolvedMessage,
            keepVisible: keepVisible,
            snoozeMinutes: snoozeMinutes,
            configuredStyle: configuredStyle
        )
        activeClockOutContexts[taskID] = ActiveClockOutContext(
            taskID: taskID,
            title: title,
            customMessage: customMessage,
            keepVisible: keepVisible,
            snoozeMinutes: snoozeMinutes,
            configuredStyle: configuredStyle,
            targetWorkEnd: activeClockOutSession(at: now)?.workEnd,
            lastMessage: resolvedMessage
        )
        reminders.show(content, style: resolvedStyle)
        return resolvedMessage
    }

    func hasPendingSnoozeReminder(taskID: String) -> Bool {
        snoozeTimers[taskID] != nil
    }

    private func scheduleSnoozeReminder(taskID: String, minutes: Int, show: @escaping @MainActor () -> Void) {
        cancelSnoozeReminder(taskID: taskID)
        let interval = TimeInterval(max(1, minutes) * 60)
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.snoozeTimers.removeValue(forKey: taskID)
                show()
            }
        }
        timer.tolerance = min(5, interval * 0.1)
        snoozeTimers[taskID] = timer
    }

    private func cancelSnoozeReminder(taskID: String) {
        snoozeTimers.removeValue(forKey: taskID)?.invalidate()
    }

    // MARK: - 智能健康提醒静默感知与弹窗

    /// 评估当前时刻是否应静默健康提醒；返回 `nil` 表示可正常弹出。
    public func evaluateHealthQuietReason(
        at now: Date = Date(),
        options: HealthQuietOptions = HealthQuietOptions()
    ) -> HealthReminderQuietReason? {
        let activeSession = activeClockOutSession(at: now)
        let sessionDate = activeSession?.sessionDate ?? now
        let hasSchedule = activeSession != nil || workCalendar.hasActiveWorkSchedule(on: now)

        if options.onlyDuringWorkHours, !hasSchedule {
            let label = workCalendar.dayInfo(now).name ?? "休息日"
            return .nonWorkday(label: label)
        }

        if options.skipWhenClockedOut,
           let clockOut = workCalendar.clockOut(on: sessionDate),
           now >= clockOut {
            return .clockedOut(at: clockOut)
        }

        if options.onlyDuringWorkHours {
            if let workStart = workCalendar.workStart(on: sessionDate), now < workStart {
                return .outsideWorkHours(detail: "尚未到上班时间（\(WorkCalendar.hmText(workStart))）")
            }
            if let workEnd = workCalendar.effectiveWorkEnd(on: sessionDate), now > workEnd {
                return .outsideWorkHours(detail: "已过下班时间（\(WorkCalendar.hmText(workEnd))）")
            }
        }

        if options.skipDuringMeeting, let meeting = ongoingMeetingProvider?(now) {
            return .inMeeting(title: meeting.title, endDate: meeting.endDate)
        }

        return nil
    }

    private func presentHealthReminder(
        taskID: String,
        presetKind: HealthReminderPresetKind,
        title: String,
        message: String,
        options: HealthQuietOptions,
        snoozeMinutes: Int,
        style: ReminderStyle
    ) {
        let content = ReminderContent(
            id: Self.healthReminderID(for: taskID),
            title: title,
            message: message,
            systemImage: presetKind.systemImage,
            source: .scheduler,
            targetPluginID: Self.schedulerPluginID,
            isPersistent: false,
            actions: [
                ReminderAction(id: "snooze", title: "\(snoozeMinutes) 分钟后") { [weak self] in
                    self?.scheduleSnoozeReminder(taskID: taskID, minutes: snoozeMinutes) { [weak self] in
                        guard let self else { return }
                        let current = Date()
                        if self.evaluateHealthQuietReason(at: current, options: options) != nil {
                            return
                        }
                        self.presentHealthReminder(
                            taskID: taskID,
                            presetKind: presetKind,
                            title: title,
                            message: message,
                            options: options,
                            snoozeMinutes: snoozeMinutes,
                            style: style
                        )
                    }
                },
                ReminderAction(id: "done", title: "已休息", isPrimary: true) { [weak self] in
                    self?.cancelSnoozeReminder(taskID: taskID)
                },
            ]
        )
        reminders.show(content, style: style)
    }

    /// 检测到钉钉已打下班卡时，自动消除所有正在桌面上显示或延后中的下班打卡提醒与健康提醒。
    public func dismissActiveClockOutReminders() {
        for task in tasks where task.actionID == Self.coreClockOutReminderActionID {
            cancelSnoozeReminder(taskID: task.id)
            activeClockOutContexts.removeValue(forKey: task.id)
            reminders.dismiss(id: Self.clockOutReminderID(for: task.id), handledActionTitle: "已检测到下班打卡")
        }
        dismissActiveHealthReminders(handledActionTitle: "已检测到下班打卡")
    }

    /// 消除所有正在显示或延后中的智能健康提醒。
    public func dismissActiveHealthReminders(handledActionTitle: String? = nil) {
        for task in tasks where task.actionID == Self.coreHealthReminderActionID {
            cancelSnoozeReminder(taskID: task.id)
            reminders.dismiss(id: Self.healthReminderID(for: task.id), handledActionTitle: handledActionTitle)
        }
    }

    /// 工作日历或加班时长变更后，自动对账正在显示或延后中的下班打卡提醒：
    /// - 下班时间顺延到未来或当日取消上班/加班：自动关闭旧卡片并取消稍后提醒定时器；
    /// - 仍在提醒窗口内但下班时间变化：原地刷新可见卡片文案。
    private func reconcileActiveClockOutReminders(now: Date) {
        let activeIDs = Array(activeClockOutContexts.keys)
        for taskID in activeIDs {
            guard let active = activeClockOutContexts[taskID] else { continue }
            let reminderID = Self.clockOutReminderID(for: taskID)
            guard let task = tasks.first(where: { $0.id == taskID }),
                  task.isEnabled,
                  task.actionID == Self.coreClockOutReminderActionID else {
                cancelSnoozeReminder(taskID: taskID)
                activeClockOutContexts.removeValue(forKey: taskID)
                reminders.dismiss(id: reminderID)
                continue
            }
            guard task.schedule.kind == .beforeWorkEnd else { continue }

            let isPresenting = reminders.isPresenting(id: reminderID)
            let hasSnooze = snoozeTimers[taskID] != nil
            if !isPresenting && !hasSnooze {
                activeClockOutContexts.removeValue(forKey: taskID)
                continue
            }

            guard let session = activeClockOutSession(at: now) else {
                cancelSnoozeReminder(taskID: taskID)
                activeClockOutContexts.removeValue(forKey: taskID)
                reminders.dismiss(id: reminderID, handledActionTitle: "今日已无下班安排")
                continue
            }

            guard session.workEnd != active.targetWorkEnd else { continue }

            let lead = TimeInterval(max(0, task.schedule.minutesBeforeWorkEnd) * 60)
            let newFireAt = session.workEnd.addingTimeInterval(-lead)
            if newFireAt > now {
                let isOvertime = workCalendar.overtimeHours(on: session.sessionDate) > 0
                let handledTitle = isOvertime
                    ? "已设加班，顺延至 \(session.offWorkText)"
                    : "下班时间已顺延至 \(session.offWorkText)"
                cancelSnoozeReminder(taskID: taskID)
                activeClockOutContexts.removeValue(forKey: taskID)
                reminders.dismiss(id: reminderID, handledActionTitle: handledTitle)
            } else {
                var updated = active
                updated.targetWorkEnd = session.workEnd
                if isPresenting {
                    let refreshedMessage = buildClockOutMessage(customMessage: active.customMessage, now: now)
                    updated.lastMessage = refreshedMessage
                    let content = makeClockOutReminderContent(
                        taskID: taskID,
                        title: active.title,
                        customMessage: active.customMessage,
                        resolvedMessage: refreshedMessage,
                        keepVisible: active.keepVisible,
                        snoozeMinutes: active.snoozeMinutes,
                        configuredStyle: active.configuredStyle
                    )
                    let resolvedStyle = Self.resolveClockOutStyle(
                        configured: active.configuredStyle,
                        keepVisible: active.keepVisible
                    )
                    reminders.updateVisible(content, style: resolvedStyle)
                }
                activeClockOutContexts[taskID] = updated
            }
        }
    }

    // MARK: - 任务管理

    public func saveTask(_ incoming: ScheduledTask, now: Date = Date()) {
        var task = incoming
        task.name = task.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if task.name.isEmpty {
            task.name = action(id: task.actionID)?.defaultName ?? "未命名定时任务"
        }
        if !task.isEnabled {
            cancelSnoozeReminder(taskID: task.id)
            activeClockOutContexts.removeValue(forKey: task.id)
            reminders.dismiss(id: Self.clockOutReminderID(for: task.id))
            reminders.dismiss(id: Self.healthReminderID(for: task.id))
        }
        task.updatedAt = now
        task.nextRunAt = task.isEnabled ? task.schedule.nextRun(after: now, workCalendar: workCalendar) : nil
        store.saveTask(task)
        tasks = store.allTasks()
        if task.isEnabled {
            reconcileActiveClockOutReminders(now: now)
        }
    }

    public func setEnabled(taskID: String, enabled: Bool, now: Date = Date()) {
        guard var task = tasks.first(where: { $0.id == taskID }) else { return }
        if !enabled {
            cancelSnoozeReminder(taskID: taskID)
            activeClockOutContexts.removeValue(forKey: taskID)
            reminders.dismiss(id: Self.clockOutReminderID(for: taskID))
            reminders.dismiss(id: Self.healthReminderID(for: taskID))
        }
        task.isEnabled = enabled
        task.updatedAt = now
        task.nextRunAt = enabled ? task.schedule.nextRun(after: now, workCalendar: workCalendar) : nil
        store.saveTask(task)
        tasks = store.allTasks()
    }

    public func deleteTask(id: String, deleteRuns: Bool = false) {
        cancelSnoozeReminder(taskID: id)
        activeClockOutContexts.removeValue(forKey: id)
        reminders.dismiss(id: Self.clockOutReminderID(for: id))
        reminders.dismiss(id: Self.healthReminderID(for: id))
        store.deleteTask(id: id, deleteRuns: deleteRuns)
        tasks = store.allTasks()
        if deleteRuns {
            recentRuns = store.recentRuns(limit: 200)
        }
    }

    public func clearRuns(taskID: String? = nil) {
        store.clearRuns(taskID: taskID)
        recentRuns = store.recentRuns(limit: 200)
    }

    /// 当工作日历规则、加班或节假日发生变动时，重新计算启用任务的下一次触发时间，并同步对账活跃的下班打卡提醒。
    public func recomputeNextRuns(now: Date = Date()) {
        var changed = false
        for var task in tasks where task.isEnabled {
            let next = task.schedule.nextRun(after: now, workCalendar: workCalendar)
            if task.nextRunAt != next {
                task.nextRunAt = next
                task.updatedAt = now
                store.saveTask(task)
                changed = true
            }
        }
        if changed {
            tasks = store.allTasks()
        }
        reconcileActiveClockOutReminders(now: now)
    }

    private func ensureNextRunsInitialized(now: Date) {
        var changed = false
        for var task in tasks where task.isEnabled && task.nextRunAt == nil {
            task.nextRunAt = task.schedule.nextRun(after: now, workCalendar: workCalendar)
            task.updatedAt = now
            store.saveTask(task)
            changed = true
        }
        if changed {
            tasks = store.allTasks()
        }
    }

    // MARK: - 调度判定与执行

    public nonisolated static func evaluateDue(
        task: ScheduledTask,
        now: Date,
        isWorkday: (Date) -> Bool,
        workEndOnDay: ((Date) -> Date?)? = nil,
        calendar: Calendar = .current
    ) -> DueDecision {
        guard task.isEnabled, let scheduledFor = task.nextRunAt else { return .notDue }
        guard now >= scheduledFor else { return .notDue }

        let next = task.schedule.nextRun(
            after: now,
            isWorkday: isWorkday,
            workEndOnDay: workEndOnDay,
            calendar: calendar
        )
        let slotKey = task.schedule.slotKey(for: scheduledFor, calendar: calendar)
        if task.lastFiredSlot == slotKey {
            if let next { return .advanceOnly(nextRunAt: next) }
            return .notDue
        }

        let delay = now.timeIntervalSince(scheduledFor)
        if delay <= onTimeGraceSeconds {
            return .fire(trigger: .scheduled, scheduledFor: scheduledFor, slotKey: slotKey, nextRunAt: next)
        }

        if task.misfirePolicy == .runIfMissedToday,
           task.schedule.kind != .interval,
           calendar.isDate(now, inSameDayAs: scheduledFor) {
            if (task.schedule.kind == .workdays || task.schedule.kind == .beforeWorkEnd) && !isWorkday(now) {
                if let next { return .advanceOnly(nextRunAt: next) }
                return .notDue
            }
            return .fire(trigger: .misfireCatchUp, scheduledFor: scheduledFor, slotKey: slotKey, nextRunAt: next)
        }

        if let next {
            return .advanceOnly(nextRunAt: next)
        }
        return .notDue
    }

    public func tick(now: Date = Date()) {
        let currentTasks = tasks
        var updatedAny = false

        for task in currentTasks {
            guard !runningTaskIDs.contains(task.id) else { continue }
            let decision = Self.evaluateDue(
                task: task,
                now: now,
                isWorkday: { day in
                    task.schedule.kind == .beforeWorkEnd
                        ? self.workCalendar.hasActiveWorkSchedule(on: day)
                        : self.workCalendar.isWorkday(day)
                },
                workEndOnDay: { self.workCalendar.effectiveWorkEnd(on: $0) }
            )
            switch decision {
            case .notDue:
                continue
            case .advanceOnly(let nextRunAt):
                var mutable = task
                mutable.nextRunAt = nextRunAt
                mutable.updatedAt = now
                store.saveTask(mutable)
                updatedAny = true
            case .fire(let trigger, let scheduledFor, let slotKey, let nextRunAt):
                var mutable = task
                mutable.lastFiredSlot = slotKey
                mutable.nextRunAt = nextRunAt
                mutable.updatedAt = now
                store.saveTask(mutable)
                runningTaskIDs.insert(task.id)
                updatedAny = true
                Task { @MainActor [weak self] in
                    await self?.execute(task: mutable, trigger: trigger, scheduledFor: scheduledFor, now: now)
                }
            }
        }

        if updatedAny {
            tasks = store.allTasks()
        }
    }

    public func runNow(taskID: String, now: Date = Date()) async {
        guard let task = tasks.first(where: { $0.id == taskID }),
              !runningTaskIDs.contains(taskID) else {
            return
        }
        runningTaskIDs.insert(taskID)
        await execute(task: task, trigger: .manual, scheduledFor: now, now: now)
    }

    private func execute(task: ScheduledTask, trigger: TaskTrigger, scheduledFor: Date, now: Date = Date()) async {
        defer {
            runningTaskIDs.remove(task.id)
        }

        let startedAt = Date()
        let runRecord = ScheduledTaskRun(
            taskID: task.id,
            taskName: task.name,
            actionID: task.actionID,
            trigger: trigger,
            status: .running,
            startedAt: startedAt,
            summary: "正在执行…"
        )
        let runID = store.insertRun(runRecord)
        recentRuns = store.recentRuns(limit: 200)

        let outcome: ScheduledTaskOutcome
        if let action = actionsByID[task.actionID] {
            var mergedParams = action.defaultParameters
            for (k, v) in task.parameters {
                mergedParams[k] = v
            }
            let ctx = ScheduledTaskExecutionContext(
                task: task,
                trigger: trigger,
                scheduledFor: scheduledFor,
                now: now,
                parameters: mergedParams
            )
            outcome = await action.execute(ctx)
        } else {
            outcome = .failed(
                summary: "未找到执行动作（\(task.actionID)），对应插件可能已停用",
                detail: "请先在「设置 → 通用 → 功能插件」启用对应的插件后重试。",
                actionTitle: "打开设置",
                actionSettingsPageID: "general"
            )
        }

        let finishedAt = Date()
        if let runID {
            store.updateRun(
                id: runID,
                status: outcome.status,
                finishedAt: finishedAt,
                summary: outcome.summary,
                detail: outcome.detail
            )
        }
        store.pruneRuns(keepingLatest: 200)

        var latestTask = store.task(id: task.id) ?? task
        latestTask.lastRunAt = finishedAt
        latestTask.lastStatus = outcome.status
        latestTask.lastSummary = outcome.summary
        latestTask.updatedAt = finishedAt
        store.saveTask(latestTask)

        tasks = store.allTasks()
        recentRuns = store.recentRuns(limit: 200)

        notifyIfNeeded(task: latestTask, outcome: outcome)
    }

    private func notifyIfNeeded(task: ScheduledTask, outcome: ScheduledTaskOutcome) {
        let shouldNotify: Bool
        if let override = outcome.shouldNotifyOverride {
            shouldNotify = override
        } else {
            switch task.notifyPolicy {
            case .onSuccessAndFailure:
                shouldNotify = outcome.status == .succeeded || outcome.status == .failed
            case .onFailureOnly:
                shouldNotify = outcome.status == .failed
            case .always:
                shouldNotify = true
            case .never:
                shouldNotify = false
            }
        }
        guard shouldNotify else { return }

        let titlePrefix: String
        let icon: String
        switch outcome.status {
        case .succeeded:
            titlePrefix = "定时任务已完成"
            icon = "checkmark.circle.fill"
        case .skipped:
            titlePrefix = "定时任务提醒"
            icon = "exclamationmark.circle.fill"
        case .failed:
            titlePrefix = "定时任务执行失败"
            icon = "xmark.octagon.fill"
        case .running:
            return
        }

        let primaryAction: ReminderAction
        if let settingsPageID = outcome.actionSettingsPageID {
            let label = outcome.actionTitle ?? "去设置"
            primaryAction = ReminderAction(id: "open", title: label, isPrimary: true) { [weak self] in
                self?.openSettings(settingsPageID)
            }
        } else if let pluginID = outcome.actionPluginID {
            let label = outcome.actionTitle ?? "查看详情"
            primaryAction = ReminderAction(id: "open", title: label, isPrimary: true) { [weak self] in
                self?.openPlugin(pluginID)
            }
        } else {
            let label = outcome.actionTitle ?? "查看定时任务"
            primaryAction = ReminderAction(id: "open", title: label, isPrimary: true) { [weak self] in
                self?.openPlugin(Self.schedulerPluginID)
            }
        }

        let content = ReminderContent(
            id: "scheduler.result.\(task.id)",
            title: "\(titlePrefix)：\(task.name)",
            message: outcome.summary,
            systemImage: icon,
            source: .scheduler,
            targetPluginID: outcome.actionSettingsPageID == nil ? (outcome.actionPluginID ?? Self.schedulerPluginID) : nil,
            targetSettingsPage: outcome.actionSettingsPageID,
            actions: [
                ReminderAction(id: "close", title: "知道了") {},
                primaryAction,
            ]
        )
        reminders.show(content, style: task.notifyStyle)
    }

    // MARK: - 统计与展示辅助

    public var enabledTaskCount: Int {
        tasks.filter(\.isEnabled).count
    }

    public func nextUpcomingTask(now: Date = Date()) -> (task: ScheduledTask, fireAt: Date)? {
        tasks
            .compactMap { task -> (ScheduledTask, Date)? in
                guard task.isEnabled, let fireAt = task.nextRunAt, fireAt > now else { return nil }
                return (task, fireAt)
            }
            .min { $0.1 < $1.1 }
    }

    public func todayRunCounts(now: Date = Date()) -> (succeeded: Int, skipped: Int, failed: Int) {
        let cal = Calendar.current
        var s = 0, k = 0, f = 0
        for run in recentRuns where cal.isDate(run.startedAt, inSameDayAs: now) {
            switch run.status {
            case .succeeded: s += 1
            case .skipped: k += 1
            case .failed: f += 1
            case .running: break
            }
        }
        return (s, k, f)
    }
}
