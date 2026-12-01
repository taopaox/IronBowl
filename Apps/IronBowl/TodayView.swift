import AppKit
import CalendarPlugin
import IronBowlKit
import SwiftUI
import ZentaoLogPlugin

/// 全新「今天」工作台首页：聚合当日考勤工时、快捷录入、待办、会议日程、禅道日报、插件概览、提醒与 Agent 最近对话。
struct TodayView: View {
    let app: AppModel

    @Environment(\.sidebarCollapsed) private var sidebarCollapsed

    private var currentNow: Date {
        let _ = app.now
        return Date()
    }

    private var todayString: String {
        WorkCalendar.dayString(currentNow)
    }

    var body: some View {
        let now = currentNow
        let todayDS = WorkCalendar.dayString(now)

        VStack(spacing: 0) {
            todayTopBar(now: now)
            Divider().overlay(DS.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    greetingHeader(now: now)
                    TodayWorkHeroCard(app: app, now: now)
                    TodayQuickCaptureBar(app: app, todayString: todayDS)

                    HStack(alignment: .top, spacing: 18) {
                        leftPrimaryColumn(now: now, todayString: todayDS)
                            .frame(maxWidth: .infinity, alignment: .topLeading)

                        rightContextColumn(now: now)
                            .frame(width: DS.s(320), alignment: .topLeading)
                    }

                    quickActionsBar
                }
                .frame(maxWidth: 1120, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .scrollIndicators(.never)
        }
        .background(DS.canvas)
    }

    // MARK: - 顶栏

    private func todayTopBar(now: Date) -> some View {
        let cal = app.workCalendar
        let info = cal.dayInfo(now)
        let nextHoliday = cal.nextHoliday(after: now)

        return HStack(spacing: 10) {
            Text("今天")
                .font(DS.pageTitle)

            HStack(spacing: 6) {
                Text(CN.monthDay(now) + " " + CN.weekday(now) + " · " + WorkCalendar.lunarString(now))
                    .font(DS.font(12.5, .medium))
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(1)

                if !info.isWorkday {
                    Tag(info.name ?? "休", color: DS.danger)
                } else if info.kind == .makeupWorkday {
                    Tag("补班", color: DS.warning)
                }

                if let nextHoliday {
                    let days = Calendar.current.dateComponents(
                        [.day],
                        from: Calendar.current.startOfDay(for: now),
                        to: nextHoliday.date
                    ).day ?? 0
                    if days > 0 {
                        Text("距\(nextHoliday.name) \(days) 天")
                            .font(DS.font(11.5, .medium))
                            .monospacedDigit()
                            .foregroundStyle(DS.brand)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DS.brand.opacity(0.12), in: .capsule)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(DS.well, in: .capsule)

            Spacer(minLength: 8)

            Button {
                app.open(plugin: AppModel.agentID)
            } label: {
                Label("问 Agent", systemImage: "bubble.left.and.bubble.right")
                    .font(DS.font(12.5, .medium))
            }
            .buttonStyle(.dsSecondary)
            .help("进入 Agent 多轮对话工作台")

            Button {
                app.commandPalette.show()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(DS.font(12))
                    Text("搜索")
                        .font(DS.font(12.5))
                    Text("⌘K")
                        .font(DS.font(10.5, .medium))
                        .foregroundStyle(DS.textTertiary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(DS.well, in: .rect(cornerRadius: 4))
                }
            }
            .buttonStyle(.dsSecondary)
            .help("打开全局命令面板与全文搜索 (⌘K)")
        }
        .padding(.leading, sidebarCollapsed ? 120 : 28)
        .padding(.trailing, 28)
        .frame(height: 52)
        .padding(.top, 8)
        .windowTitleBar()
        .animation(MainView.sidebarAnimation, value: sidebarCollapsed)
    }

    // MARK: - 问候与天气

    private func greetingHeader(now: Date) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(app.userProfile.greeting(for: now))
                    .font(DS.font(24, .semibold))
                    .foregroundStyle(DS.text)
                DSSloganView(style: .inline)
            }

            Spacer(minLength: 12)

            if let calendarModel = app.calendarModel {
                TodayWeatherPill(model: calendarModel, app: app, now: now)
            }
        }
    }

    // MARK: - 左栏：待办 / 日程 / 今日日报

    @ViewBuilder
    private func leftPrimaryColumn(now: Date, todayString: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if app.enabledIDs.contains("todo") {
                TodayTodosCard(app: app, now: now, todayString: todayString)
            }

            if let calendarModel = app.calendarModel, shouldShowMeetingsCard(model: calendarModel, now: now) {
                TodayMeetingsCard(app: app, model: calendarModel, now: now)
            }

            if app.enabledIDs.contains(ZentaoLogPlugin.pluginID),
               let zentaoPlugin = app.plugin(ZentaoLogPlugin.pluginID) {
                let attachment = ChatCardAttachment(
                    cardID: "zentao.daily.interactive:\(todayString)",
                    label: "今日日报",
                    valueSnapshot: "",
                    detailSnapshot: todayString
                )
                if let interactiveView = zentaoPlugin.makeInteractiveChatCard(for: attachment) {
                    interactiveView
                }
            }

            if !app.enabledIDs.contains("todo"),
               !app.enabledIDs.contains(ZentaoLogPlugin.pluginID),
               app.calendarModel == nil {
                DSCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("核心业务插件已停用")
                            .font(DS.sectionTitle)
                        Text("可在设置中重新启用「待办」「万年历」「禅道日志」等插件，或直接打开 Agent 开始协作。")
                            .font(DS.caption)
                            .foregroundStyle(DS.textSecondary)
                        HStack(spacing: 8) {
                            Button("打开设置") { app.openSettings(page: "plugins") }
                                .buttonStyle(.dsSecondary)
                            Button("进入 Agent") { app.open(plugin: AppModel.agentID) }
                                .buttonStyle(.dsPrimary)
                        }
                    }
                }
            }
        }
    }

    private func shouldShowMeetingsCard(model: CalendarModel, now: Date) -> Bool {
        if !model.meetings.events(on: now).isEmpty { return true }
        return app.settings[MeetingKeys.systemCalendarEnabled]
            || app.settings[MeetingKeys.dingtalkCalendarEnabled]
    }

    // MARK: - 右栏：概览 / 提醒 / 定时任务 / 便签 / Agent

    @ViewBuilder
    private func rightContextColumn(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            TodayOverviewGridCard(app: app)
            TodayRemindersCard(app: app)
            if app.scheduler.enabledTaskCount > 0 {
                TodaySchedulerCard(app: app, now: now)
            }
            if app.enabledIDs.contains("scratchpad"), !app.context.scratchpad.notes.isEmpty {
                TodayScratchpadCard(app: app)
            }
            TodayRecentAgentCard(app: app)
        }
    }

    // MARK: - 底部快捷动作条

    @ViewBuilder
    private var quickActionsBar: some View {
        let actions = app.enabledPlugins.flatMap(\.quickActions)
        if !actions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("快捷操作")
                    .font(DS.font(12.5, .medium))
                    .foregroundStyle(DS.textSecondary)

                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(actions) { action in
                            Button {
                                action.action()
                            } label: {
                                Label(action.title, systemImage: action.systemImage)
                            }
                            .buttonStyle(.dsChip)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            .padding(.top, 2)
        }
    }
}

// MARK: - 天气胶囊

private struct TodayWeatherPill: View {
    let model: CalendarModel
    let app: AppModel
    let now: Date
    @State private var hovering = false

    var body: some View {
        if let weather = model.weather {
            let todayDay = weather.day(WorkCalendar.dayString(now)) ?? weather.days.first
            Button {
                app.open(plugin: CalendarPlugin.pluginID)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: weather.symbol)
                        .font(DS.font(20, .medium))
                        .foregroundStyle(DS.brand)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("\(Int(weather.temperature.rounded()))°")
                                .font(DS.font(17, .semibold))
                                .monospacedDigit()
                                .foregroundStyle(DS.text)
                            Text("\(weather.city) · \(weather.text)")
                                .font(DS.font(12.5, .medium))
                                .foregroundStyle(DS.textSecondary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 6) {
                            if let todayDay {
                                Text("\(Int(todayDay.low.rounded()))° ~ \(Int(todayDay.high.rounded()))°")
                                    .font(DS.font(11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(DS.textTertiary)
                            }
                            if let aqi = weather.aqi, let category = weather.resolvedAQICategory {
                                Text("空气 \(aqi) \(category)")
                                    .font(DS.font(11))
                                    .foregroundStyle(DS.textTertiary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(hovering ? DS.hover : DS.card, in: .rect(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(hovering ? DS.borderStrong : DS.border)
                }
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("打开万年历查看未来天气与日程")
        } else {
            Button {
                app.openSettings(page: CalendarPlugin.settingsWeatherID)
            } label: {
                Label("配置天气城市", systemImage: "cloud.sun")
                    .font(DS.font(12.5, .medium))
            }
            .buttonStyle(.dsSecondary)
        }
    }
}

// MARK: - 今日上班与考勤主卡

private struct TodayWorkHeroCard: View {
    let app: AppModel
    let now: Date

    var body: some View {
        let cal = app.workCalendar
        let info = cal.dayInfo(now)
        let ot = cal.overtimeHours(on: now)
        let hasSchedule = cal.hasActiveWorkSchedule(on: now)
        let end = cal.effectiveWorkEnd(on: now)
        let clockIn = cal.clockIn(on: now)
        let clockOut = cal.clockOut(on: now)
        let anomalies = cal.attendanceAnomalies(on: now, now: now)
        let isWorkday = info.isWorkday
        let presets: [Double] = isWorkday ? [1, 2, 3, 4] : [2, 4, 6, 8]

        DSCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: hasSchedule ? "briefcase.fill" : "cup.and.saucer.fill")
                        .font(DS.font(13))
                        .foregroundStyle(hasSchedule ? (ot > 0 ? .purple : DS.brand) : DS.toggle)

                    Text(statusTitle(info: info, ot: ot))
                        .font(DS.font(14, .semibold))
                        .foregroundStyle(DS.text)

                    if ot > 0 {
                        Tag("加班 +\(WorkCalendar.hoursText(ot))h", color: .purple)
                    } else if clockIn != nil {
                        Tag("已打卡", color: DS.success)
                    }

                    if cal.isDingTalkEnabled, clockIn == nil, cal.attendanceIssue?.needsUserAction == true {
                        Tag("钉钉同步异常", color: DS.warning)
                    }

                    Spacer(minLength: 8)

                    if cal.isDingTalkEnabled {
                        Button {
                            Task { await cal.syncAttendance(for: now) }
                        } label: {
                            HStack(spacing: 4) {
                                if cal.isSyncingAttendance {
                                    ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(DS.font(11.5))
                                }
                                Text(cal.isSyncingAttendance ? "同步中" : "同步打卡")
                                    .font(DS.font(12))
                            }
                        }
                        .buttonStyle(.dsSecondary)
                        .disabled(cal.isSyncingAttendance)
                    }

                    Button {
                        app.showOvertimeEditorSheet = true
                    } label: {
                        Label("自定义加班", systemImage: "slider.horizontal.3")
                            .font(DS.font(12))
                    }
                    .buttonStyle(.dsSecondary)
                }

                if hasSchedule {
                    workScheduleContent(cal: cal, end: end, ot: ot, clockIn: clockIn, clockOut: clockOut)
                } else {
                    offDayContent(cal: cal, clockIn: clockIn, info: info)
                }

                if !anomalies.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(DS.font(11.5))
                            .foregroundStyle(DS.warning)
                        Text(anomalies.map(\.displayName).joined(separator: " · "))
                            .font(DS.caption)
                            .foregroundStyle(DS.warning)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DS.warning.opacity(0.09), in: .rect(cornerRadius: 8))
                }

                Divider().overlay(DS.border)

                HStack(spacing: 6) {
                    Text(isWorkday ? "快捷加班" : "休息日加班")
                        .font(DS.caption)
                        .foregroundStyle(DS.textSecondary)

                    ForEach(presets, id: \.self) { hours in
                        let selected = abs(ot - hours) < 0.01
                        Button("+\(WorkCalendar.hoursText(hours))h") {
                            cal.toggleOvertimeHours(hours, on: now)
                        }
                        .buttonStyle(.dsChip(selected: selected))
                    }

                    if ot > 0 {
                        Button("清除") {
                            cal.setOvertimeHours(0, on: now)
                        }
                        .buttonStyle(.dsGhost)
                    }

                    Spacer(minLength: 4)

                    Text(cal.scheduleText(on: now))
                        .font(DS.caption)
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func statusTitle(info: DayInfo, ot: Double) -> String {
        if info.isWorkday { return "今天上班" }
        if ot > 0 { return "\(info.name ?? "休息日")加班" }
        return info.name ?? "今天休息"
    }

    @ViewBuilder
    private func workScheduleContent(
        cal: WorkCalendar,
        end: Date?,
        ot: Double,
        clockIn: Date?,
        clockOut: Date?
    ) -> some View {
        let progress = cal.workProgress(on: now) ?? 0
        let finished = end.map { $0 <= now } ?? true
        let accent: Color = ot > 0 ? .purple : (finished ? DS.success : DS.brand)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let end, end > now {
                    Text("距下班 \(remainingTimeText(to: end, from: now))")
                        .font(DS.font(24, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(DS.text)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "moon.stars.fill")
                            .font(DS.font(18))
                            .foregroundStyle(DS.brand)
                        Text(clockOut != nil ? "已下班打卡，辛苦了" : "已到下班时间，辛苦了")
                            .font(DS.font(22, .semibold))
                            .foregroundStyle(DS.text)
                    }
                }

                Spacer(minLength: 8)

                Text("\(Int(((finished ? 1 : progress) * 100).rounded()))%")
                    .font(DS.font(15, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
            }

            GeometryReader { geo in
                let clamped = min(1, max(0, finished ? 1 : progress))
                let fillWidth = clamped > 0 ? max(6, geo.size.width * clamped) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(DS.well)
                    if fillWidth > 0 {
                        Capsule().fill(accent).frame(width: fillWidth)
                    }
                }
            }
            .frame(height: 6)

            HStack(spacing: 14) {
                Label(
                    clockIn != nil ? "上班打卡 \(WorkCalendar.hmText(clockIn!))" : "上班 \(cal.onWorkTimeText(on: now))",
                    systemImage: "sunrise"
                )
                .foregroundStyle(clockIn != nil ? DS.success : DS.textSecondary)

                if let clockOut {
                    Label("下班打卡 \(WorkCalendar.hmText(clockOut))", systemImage: "checkmark.circle")
                        .foregroundStyle(DS.success)
                } else if let endText = cal.offWorkTimeText(on: now) {
                    Label("预计下班 \(endText)", systemImage: "sunset")
                        .foregroundStyle(ot > 0 ? .purple : DS.textSecondary)
                }

                if let stay = cal.actualStayHours(on: now) {
                    Label("在岗 \(WorkCalendar.hoursText(stay))h", systemImage: "clock")
                        .foregroundStyle(DS.textSecondary)
                }
            }
            .font(DS.font(12).monospacedDigit())
        }
    }

    private func offDayContent(cal: WorkCalendar, clockIn: Date?, info: DayInfo) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let clockIn {
                    Text("已打卡 \(WorkCalendar.hmText(clockIn))")
                        .font(DS.font(22, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(DS.text)
                    Text("若今天计划加班，可在下方一键设置加班时长并开启下班倒计时。")
                        .font(DS.caption)
                        .foregroundStyle(DS.textSecondary)
                } else {
                    Text("好好休息")
                        .font(DS.font(22, .semibold))
                        .foregroundStyle(DS.text)
                    if let next = cal.nextHoliday(after: now) {
                        let days = Calendar.current.dateComponents(
                            [.day],
                            from: Calendar.current.startOfDay(for: now),
                            to: next.date
                        ).day ?? 0
                        Text("\(info.name ?? "休息日") · 距离 \(next.name) 还有 \(days) 天")
                            .font(DS.caption)
                            .foregroundStyle(DS.textSecondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 一句话快捷录入条

private enum TodayCaptureMode: String, CaseIterable, Identifiable {
    case todo
    case dailyLog
    case note
    case agent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .todo: "记待办"
        case .dailyLog: "记日报"
        case .note: "随手记"
        case .agent: "问 Agent"
        }
    }

    var systemImage: String {
        switch self {
        case .todo: "checklist"
        case .dailyLog: "square.and.pencil"
        case .note: "note.text"
        case .agent: "bubble.left.and.bubble.right"
        }
    }

    var placeholder: String {
        switch self {
        case .todo: "添加一个今日待办，比如：下午 4 点前完成接口联调"
        case .dailyLog: "说一句今天做了什么，自动解析写入禅道日报草稿…"
        case .note: "快速记录一条随手便签（可稍后转待办或转日报）"
        case .agent: "直接向 Agent 提问或发起任务，将自动打开对话页…"
        }
    }
}

private struct TodayQuickCaptureBar: View {
    let app: AppModel
    let todayString: String

    @State private var mode: TodayCaptureMode = .todo
    @State private var text = ""
    @State private var isSubmitting = false
    @State private var feedback: (text: String, isError: Bool)?
    @FocusState private var focused: Bool

    private var availableModes: [TodayCaptureMode] {
        var list: [TodayCaptureMode] = []
        if app.enabledIDs.contains("todo") { list.append(.todo) }
        if app.enabledIDs.contains(ZentaoLogPlugin.pluginID) { list.append(.dailyLog) }
        if app.enabledIDs.contains("scratchpad") { list.append(.note) }
        list.append(.agent)
        return list
    }

    private var activeMode: TodayCaptureMode {
        availableModes.contains(mode) ? mode : (availableModes.first ?? .agent)
    }

    var body: some View {
        DSCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(availableModes) { item in
                        let selected = activeMode == item
                        Button {
                            mode = item
                            feedback = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: item.systemImage)
                                    .font(DS.font(11.5))
                                Text(item.title)
                                    .font(DS.font(12, selected ? .semibold : .regular))
                            }
                            .foregroundStyle(selected ? DS.text : DS.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(selected ? DS.selected : DS.well.opacity(0.6), in: .rect(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Text("Enter 快速提交")
                        .font(DS.font(11))
                        .foregroundStyle(DS.textTertiary)
                }

                HStack(spacing: 8) {
                    TextField(activeMode.placeholder, text: $text)
                        .textFieldStyle(.plain)
                        .font(DS.body)
                        .focused($focused)
                        .padding(.horizontal, 10)
                        .frame(height: DS.s(34))
                        .background(DS.well, in: .rect(cornerRadius: DS.controlRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: DS.controlRadius)
                                .strokeBorder(focused ? DS.borderStrong : DS.border)
                        }
                        .onSubmit {
                            Task { await submit() }
                        }

                    Button {
                        Task { await submit() }
                    } label: {
                        if isSubmitting {
                            ProgressView().controlSize(.small)
                                .frame(width: 56)
                        } else {
                            Text(activeMode == .agent ? "发送" : "记录")
                                .frame(minWidth: 44)
                        }
                    }
                    .buttonStyle(.dsPrimary)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmitting)
                }

                if let feedback {
                    HStack(spacing: 6) {
                        Image(systemName: feedback.isError ? "exclamationmark.circle" : "checkmark.circle.fill")
                            .font(DS.font(12))
                        Text(feedback.text)
                            .font(DS.caption)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            self.feedback = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(DS.font(10.5))
                                .foregroundStyle(DS.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundStyle(feedback.isError ? DS.danger : DS.success)
                }
            }
        }
    }

    private func submit() async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSubmitting else { return }

        switch activeMode {
        case .todo:
            if app.context.todos.add(title: trimmed, dueDate: todayString) != nil {
                text = ""
                feedback = ("已加入今日待办：\(trimmed)", false)
            } else {
                feedback = ("添加待办失败，请重试", true)
            }

        case .dailyLog:
            isSubmitting = true
            defer { isSubmitting = false }
            var reply: String?
            for plugin in app.enabledPlugins {
                if let result = await plugin.handleHomeInput(trimmed) {
                    reply = result
                    break
                }
            }
            let message = reply ?? "❌ 没有启用的插件能解析这条日报"
            let isError = message.hasPrefix("❌")
            feedback = (message.replacingOccurrences(of: "❌ ", with: ""), isError)
            if !isError {
                text = ""
            }

        case .note:
            if app.context.scratchpad.createNote(content: trimmed) != nil {
                text = ""
                feedback = ("已存入随手便签", false)
            } else {
                feedback = ("保存便签失败，请重试", true)
            }

        case .agent:
            text = ""
            feedback = nil
            app.openAgent(withPrompt: trimmed, startNewThread: true)
        }
    }
}

// MARK: - 今日待办卡片

private struct TodayTodosCard: View {
    let app: AppModel
    let now: Date
    let todayString: String

    private var todos: TodoStore { app.context.todos }

    private var relevantTodos: [TodoItem] {
        todos.items
            .filter { item in
                if !item.isCompleted {
                    if let due = item.dueDate, !due.isEmpty {
                        return due <= todayString
                    }
                    return false
                }
                if item.dueDate == todayString { return true }
                if let completedAt = item.completedAt, WorkCalendar.dayString(completedAt) == todayString {
                    return true
                }
                return false
            }
            .sorted { lhs, rhs in
                if lhs.isCompleted != rhs.isCompleted { return !lhs.isCompleted }
                let lhsOverdue = lhs.isOverdue(todayString: todayString)
                let rhsOverdue = rhs.isOverdue(todayString: todayString)
                if lhsOverdue != rhsOverdue { return lhsOverdue }
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.createdAt > rhs.createdAt
            }
    }

    private var incompleteCount: Int {
        relevantTodos.filter { !$0.isCompleted }.count
    }

    private var overdueCount: Int {
        relevantTodos.filter { $0.isOverdue(todayString: todayString) }.count
    }

    private var completedCount: Int {
        relevantTodos.filter(\.isCompleted).count
    }

    private var unscheduledCount: Int {
        todos.items.filter { !$0.isCompleted && ($0.dueDate?.isEmpty ?? true) }.count
    }

    var body: some View {
        DSCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .font(DS.font(13, .semibold))
                        .foregroundStyle(DS.brand)
                    Text("今日待办")
                        .font(DS.font(14, .semibold))

                    if incompleteCount > 0 {
                        Tag("待完成 \(incompleteCount)", color: DS.brand)
                    }
                    if overdueCount > 0 {
                        Tag("逾期 \(overdueCount)", color: DS.danger)
                    }
                    if completedCount > 0 {
                        Tag("已完成 \(completedCount)", color: DS.success)
                    }

                    Spacer(minLength: 8)

                    Button("全部待办") {
                        app.open(plugin: "todo")
                    }
                    .buttonStyle(.dsGhost)
                }

                if relevantTodos.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .foregroundStyle(DS.success)
                        Text("今天没有到期或逾期的待办，可以在上方快捷录入，或打开待办页规划日程。")
                            .font(DS.caption)
                            .foregroundStyle(DS.textSecondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    VStack(spacing: 6) {
                        ForEach(relevantTodos.prefix(8)) { item in
                            TodayTodoRow(
                                item: item,
                                todayString: todayString,
                                canLogToZentao: app.enabledIDs.contains(ZentaoLogPlugin.pluginID),
                                onToggle: { todos.toggleCompleted(id: item.id, now: now) },
                                onLogToDaily: {
                                    if app.context.appendDailyLogDraft?(item.title, item.estimatedHours, now) == true {
                                        todos.markLogged(id: item.id, dateString: todayString)
                                    }
                                }
                            )
                        }

                        if relevantTodos.count > 8 {
                            HStack {
                                Spacer()
                                Button("查看全部 \(relevantTodos.count) 条今日待办 →") {
                                    app.open(plugin: "todo")
                                }
                                .buttonStyle(.dsGhost)
                            }
                        }
                    }
                }

                if unscheduledCount > 0 {
                    HStack(spacing: 6) {
                        Text("另有 \(unscheduledCount) 条未安排日期的随手待办")
                            .font(DS.caption)
                            .foregroundStyle(DS.textTertiary)
                        Spacer()
                        Button("去查看") {
                            app.open(plugin: "todo")
                        }
                        .buttonStyle(.dsGhost)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }
}

private struct TodayTodoRow: View {
    let item: TodoItem
    let todayString: String
    let canLogToZentao: Bool
    let onToggle: () -> Void
    let onLogToDaily: () -> Void
    @State private var hovering = false

    var body: some View {
        let overdue = item.isOverdue(todayString: todayString)
        HStack(spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(DS.font(16))
                    .foregroundStyle(item.isCompleted ? DS.success : (overdue ? DS.danger : DS.textTertiary))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(DS.font(13.5, item.isCompleted ? .regular : .medium))
                        .strikethrough(item.isCompleted, color: DS.textTertiary)
                        .foregroundStyle(item.isCompleted ? DS.textSecondary : DS.text)
                        .lineLimit(1)

                    if item.priorityLevel != .normal, !item.isCompleted {
                        Tag(item.priorityLevel.displayName, color: item.priorityLevel.tint)
                    }
                    if overdue, let due = item.dueDate {
                        Tag("逾期 \(due)", color: DS.danger)
                    }
                }

                if !item.notes.isEmpty {
                    Text(item.notes)
                        .font(DS.font(11.5))
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if item.loggedDate == todayString {
                Tag("已入日报", color: DS.success)
            } else if canLogToZentao, hovering {
                Button("转日报", action: onLogToDaily)
                    .buttonStyle(.dsSecondary)
                    .controlSize(.small)
            } else {
                Text("\(WorkCalendar.hoursText(item.estimatedHours))h")
                    .font(DS.font(11.5))
                    .monospacedDigit()
                    .foregroundStyle(DS.textTertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(hovering ? DS.hover : DS.well.opacity(0.6), in: .rect(cornerRadius: 8))
        .onHover { hovering = $0 }
    }
}

// MARK: - 今日日程 / 会议卡片

private struct TodayMeetingsCard: View {
    let app: AppModel
    let model: CalendarModel
    let now: Date
    @State private var refreshing = false

    private var events: [MeetingEvent] {
        model.meetings.events(on: now)
    }

    var body: some View {
        DSCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                        .font(DS.font(13, .semibold))
                        .foregroundStyle(.blue)
                    Text("今日日程")
                        .font(DS.font(14, .semibold))

                    if !events.isEmpty {
                        Tag("\(events.count) 场", color: .blue)
                    }

                    Spacer(minLength: 8)

                    Button {
                        Task {
                            refreshing = true
                            await model.meetings.refresh(around: now)
                            refreshing = false
                        }
                    } label: {
                        if refreshing {
                            ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(DS.font(12))
                        }
                    }
                    .buttonStyle(.dsGhost)
                    .help("刷新今日系统日历与钉钉会议")

                    Button("打开日历") {
                        app.open(plugin: CalendarPlugin.pluginID)
                    }
                    .buttonStyle(.dsGhost)
                }

                if events.isEmpty {
                    Text("今天暂无同步到的会议或日程安排。")
                        .font(DS.caption)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 6) {
                        ForEach(events) { event in
                            TodayMeetingRow(
                                event: event,
                                now: now,
                                canLog: app.enabledIDs.contains(ZentaoLogPlugin.pluginID),
                                onLog: {
                                    _ = model.logMeeting(event, on: now)
                                }
                            )
                        }
                    }
                }
            }
        }
    }
}

private struct TodayMeetingRow: View {
    let event: MeetingEvent
    let now: Date
    let canLog: Bool
    let onLog: () -> Void
    @State private var loggedFeedback = false

    private var timeRangeText: String {
        if event.isAllDay { return "全天" }
        return "\(WorkCalendar.hmText(event.startDate))–\(WorkCalendar.hmText(event.endDate))"
    }

    private var isEnded: Bool {
        !event.isAllDay && event.endDate <= now
    }

    var body: some View {
        let ongoing = event.isOngoing(at: now)
        let minsUntil = event.minutesUntilStart(from: now)

        HStack(spacing: 10) {
            Text(timeRangeText)
                .font(DS.font(12, .medium))
                .monospacedDigit()
                .foregroundStyle(ongoing ? DS.brand : (isEnded ? DS.textTertiary : DS.textSecondary))
                .frame(width: DS.s(86), alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(event.title)
                        .font(DS.font(13.5, .medium))
                        .foregroundStyle(isEnded ? DS.textSecondary : DS.text)
                        .lineLimit(1)

                    if ongoing {
                        Tag("进行中", color: DS.brand)
                    } else if !isEnded && minsUntil > 0 && minsUntil <= 60 {
                        Tag("\(minsUntil) 分后", color: DS.warning)
                    }
                }

                let meta = [event.source.displayName, event.location ?? ""]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !meta.isEmpty {
                    Text(meta)
                        .font(DS.font(11.5))
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if let url = event.meetingURL, !isEnded {
                Button("入会") {
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(.dsPrimary)
                .controlSize(.small)
            }

            if canLog {
                Button(loggedFeedback ? "已入草稿" : "转日报") {
                    onLog()
                    loggedFeedback = true
                }
                .buttonStyle(.dsSecondary)
                .controlSize(.small)
                .disabled(loggedFeedback)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ongoing ? DS.brand.opacity(0.08) : DS.well.opacity(0.6), in: .rect(cornerRadius: 8))
    }
}

// MARK: - 右栏：插件工作台概览网格

private struct TodayOverviewGridCard: View {
    let app: AppModel

    private var cards: [HomeCard] {
        let excludedIDs: Set<String> = {
            var set: Set<String> = ["calendar.weather"]
            if app.enabledIDs.contains(ZentaoLogPlugin.pluginID) {
                set.insert("zentao.today")
            }
            return set
        }()
        return app.enabledPlugins
            .flatMap(\.homeCards)
            .filter { !excludedIDs.contains($0.id) }
    }

    var body: some View {
        if !cards.isEmpty {
            DSCard(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("工作台概览")
                        .font(DS.font(13.5, .semibold))

                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                        spacing: 8
                    ) {
                        ForEach(cards) { card in
                            OverviewMetricTile(card: card)
                        }
                    }
                }
            }
        }
    }
}

private struct OverviewMetricTile: View {
    let card: HomeCard
    @State private var hovering = false

    var body: some View {
        Button {
            card.action?()
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(card.label)
                    .font(DS.font(11.5))
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(1)
                Text(card.value())
                    .font(DS.font(15, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(DS.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let detail = card.detail(), !detail.isEmpty {
                    Text(detail)
                        .font(DS.font(11))
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? DS.hover : DS.well, in: .rect(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(hovering && card.action != nil ? DS.borderStrong : .clear)
            }
        }
        .buttonStyle(.plain)
        .disabled(card.action == nil)
        .onHover { hovering = $0 }
    }
}

// MARK: - 右栏：消息提醒

private struct TodayRemindersCard: View {
    let app: AppModel

    private var unreadRecords: [ReminderHistoryRecord] {
        app.reminders.history.filter { !$0.isRead }
    }

    private var displayRecords: [ReminderHistoryRecord] {
        if !unreadRecords.isEmpty {
            return Array(unreadRecords.prefix(4))
        }
        let today = Calendar.current
        return Array(app.reminders.history.filter { today.isDateInToday($0.createdAt) }.prefix(2))
    }

    var body: some View {
        DSCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: unreadRecords.isEmpty ? "bell" : "bell.badge")
                        .font(DS.font(13, .semibold))
                        .foregroundStyle(unreadRecords.isEmpty ? DS.textSecondary : DS.danger)
                    Text("消息提醒")
                        .font(DS.font(13.5, .semibold))
                    if !unreadRecords.isEmpty {
                        Tag("\(unreadRecords.count) 未读", color: DS.danger)
                    }
                    Spacer()
                    if !unreadRecords.isEmpty {
                        Button("已读") {
                            app.reminders.markAllRead()
                        }
                        .buttonStyle(.dsGhost)
                    }
                    Button("全部") {
                        app.open(plugin: AppModel.remindersID)
                    }
                    .buttonStyle(.dsGhost)
                }

                if displayRecords.isEmpty {
                    Text("暂无未读或今日提醒")
                        .font(DS.caption)
                        .foregroundStyle(DS.textTertiary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(displayRecords) { record in
                            Button {
                                app.reminders.setRead(id: record.id, isRead: true)
                                if let pluginID = record.targetPluginID {
                                    app.open(plugin: pluginID)
                                } else if let page = record.targetSettingsPage {
                                    app.openSettings(page: page)
                                } else {
                                    app.open(plugin: AppModel.remindersID)
                                }
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Circle()
                                        .fill(record.isRead ? DS.textTertiary.opacity(0.35) : DS.danger)
                                        .frame(width: 6, height: 6)
                                        .padding(.top, 5)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(record.title)
                                                .font(DS.font(12.5, .medium))
                                                .foregroundStyle(DS.text)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(CN.time(record.createdAt))
                                                .font(DS.font(10.5))
                                                .monospacedDigit()
                                                .foregroundStyle(DS.textTertiary)
                                        }
                                        Text(record.message)
                                            .font(DS.font(11.5))
                                            .foregroundStyle(DS.textSecondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(DS.well.opacity(0.7), in: .rect(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 右栏：定时任务

private struct TodaySchedulerCard: View {
    let app: AppModel
    let now: Date

    var body: some View {
        let upcoming = app.scheduler.nextUpcomingTask(now: now)
        let counts = app.scheduler.todayRunCounts(now: now)

        DSCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.badge.checkmark")
                        .font(DS.font(13, .semibold))
                        .foregroundStyle(.orange)
                    Text("定时任务")
                        .font(DS.font(13.5, .semibold))
                    Spacer()
                    Button("管理") {
                        app.open(plugin: TaskScheduler.schedulerPluginID)
                    }
                    .buttonStyle(.dsGhost)
                }

                if let upcoming {
                    let isRunning = app.scheduler.runningTaskIDs.contains(upcoming.task.id)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(upcoming.task.name)
                                .font(DS.font(13, .medium))
                                .lineLimit(1)
                            Text("下次 \(CN.time(upcoming.fireAt))（\(remainingTimeText(to: upcoming.fireAt, from: now))后）")
                                .font(DS.font(11.5))
                                .monospacedDigit()
                                .foregroundStyle(DS.textSecondary)
                        }
                        Spacer(minLength: 4)
                        Button {
                            Task { await app.scheduler.runNow(taskID: upcoming.task.id) }
                        } label: {
                            if isRunning {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text("运行")
                            }
                        }
                        .buttonStyle(.dsSecondary)
                        .controlSize(.small)
                        .disabled(isRunning)
                    }
                    .padding(9)
                    .background(DS.well.opacity(0.7), in: .rect(cornerRadius: 8))
                } else {
                    Text("已启用 \(app.scheduler.enabledTaskCount) 个任务，今日暂无待触发项")
                        .font(DS.caption)
                        .foregroundStyle(DS.textSecondary)
                }

                if counts.succeeded + counts.skipped + counts.failed > 0 {
                    HStack(spacing: 10) {
                        Text("今日执行")
                            .foregroundStyle(DS.textTertiary)
                        if counts.succeeded > 0 {
                            Text("成功 \(counts.succeeded)").foregroundStyle(DS.success)
                        }
                        if counts.skipped > 0 {
                            Text("跳过 \(counts.skipped)").foregroundStyle(DS.textSecondary)
                        }
                        if counts.failed > 0 {
                            Text("失败 \(counts.failed)").foregroundStyle(DS.danger)
                        }
                    }
                    .font(DS.font(11.5))
                    .monospacedDigit()
                }
            }
        }
    }
}

// MARK: - 右栏：随手便签

private struct TodayScratchpadCard: View {
    let app: AppModel
    @State private var copiedID: String?

    var body: some View {
        let notes = Array(app.context.scratchpad.notes.prefix(3))
        DSCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "note.text")
                        .font(DS.font(13, .semibold))
                        .foregroundStyle(DS.brand)
                    Text("随手便签")
                        .font(DS.font(13.5, .semibold))
                    Spacer()
                    Button("全部") {
                        app.open(plugin: "scratchpad")
                    }
                    .buttonStyle(.dsGhost)
                }

                VStack(spacing: 6) {
                    ForEach(notes) { note in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(note.tag.tint)
                                .frame(width: 7, height: 7)
                            Button {
                                app.open(plugin: "scratchpad")
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        if note.isPinned {
                                            Image(systemName: "pin.fill")
                                                .font(DS.font(10))
                                                .foregroundStyle(DS.brand)
                                        }
                                        Text(note.displayTitle)
                                            .font(DS.font(12.5, .medium))
                                            .foregroundStyle(DS.text)
                                            .lineLimit(1)
                                    }
                                    if !note.content.isEmpty {
                                        Text(note.content.replacingOccurrences(of: "\n", with: " "))
                                            .font(DS.font(11))
                                            .foregroundStyle(DS.textTertiary)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)

                            Button {
                                app.context.clipboard.copyToPasteboard(note.content)
                                copiedID = note.id
                            } label: {
                                Image(systemName: copiedID == note.id ? "checkmark" : "doc.on.doc")
                                    .font(DS.font(11.5))
                                    .foregroundStyle(copiedID == note.id ? DS.success : DS.textSecondary)
                            }
                            .buttonStyle(.dsGhost)
                            .help("复制便签内容")
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(DS.well.opacity(0.65), in: .rect(cornerRadius: 8))
                    }
                }
            }
        }
    }
}

// MARK: - 右栏：最近 Agent 对话

private struct TodayRecentAgentCard: View {
    let app: AppModel

    private var recentThreads: [ChatThread] {
        Array(app.chat.threads.prefix(3))
    }

    var body: some View {
        DSCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(DS.font(13, .semibold))
                        .foregroundStyle(DS.toggle)
                    Text("Agent 对话")
                        .font(DS.font(13.5, .semibold))
                    Spacer()
                    Button("新建") {
                        app.openAgent(startNewThread: true)
                    }
                    .buttonStyle(.dsGhost)
                    Button("进入") {
                        app.open(plugin: AppModel.agentID)
                    }
                    .buttonStyle(.dsGhost)
                }

                if recentThreads.isEmpty {
                    Text("还没有历史对话，点击下方预设提示或右上角「问 Agent」即可开始。")
                        .font(DS.caption)
                        .foregroundStyle(DS.textSecondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(recentThreads) { thread in
                            let isRunning = app.chat.isRunning(thread.id)
                            Button {
                                app.openAgentThread(thread.id)
                            } label: {
                                HStack(spacing: 8) {
                                    if isRunning {
                                        ProgressView().controlSize(.mini)
                                            .frame(width: 12, height: 12)
                                    } else {
                                        Image(systemName: thread.isPinned ? "pin.fill" : "bubble.left")
                                            .font(DS.font(11.5))
                                            .foregroundStyle(thread.isPinned ? DS.brand : DS.textSecondary)
                                    }
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(thread.title)
                                            .font(DS.font(12.5, .medium))
                                            .foregroundStyle(DS.text)
                                            .lineLimit(1)
                                        Text(thread.workspaceName)
                                            .font(DS.font(11))
                                            .foregroundStyle(DS.textTertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(DS.font(10.5))
                                        .foregroundStyle(DS.textTertiary)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .background(DS.well.opacity(0.65), in: .rect(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if app.chat.workbenchBridgeEnabled {
                    Button {
                        app.openAgent(
                            withPrompt: "帮我查看今天的考勤打卡、待办事项和禅道日报状态，并给出接下来的工作建议",
                            startNewThread: true
                        )
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(DS.font(11.5))
                                .foregroundStyle(DS.brand)
                            Text("让 Agent 盘点今日待办与工时")
                                .font(DS.font(12, .medium))
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(DS.font(10.5))
                                .foregroundStyle(DS.textTertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(DS.brand.opacity(0.08), in: .rect(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
