import AppKit
import CalendarPlugin
import IronBowlKit
import SwiftUI
import ZentaoLogPlugin

/// 「今天」工作台首页：问候与日期 → 一句话快捷录入 → 上班进度 → 待办 / 日程 / 日报 → 提醒与上下文 → 概览与快捷操作。
///
/// 布局随内容宽度自适应：宽度不足 `twoColumnMinWidth` 时退化为单列，按重要程度依次排列，
/// 避免窄窗口下主栏被固定宽度的侧栏挤压。
struct TodayView: View {
    let app: AppModel

    @Environment(\.sidebarCollapsed) private var sidebarCollapsed
    @State private var contentWidth: CGFloat = 900

    /// 达到该内容宽度才启用左右双栏。
    /// 主栏需容纳禅道日报交互卡片（约 600pt），低于此宽度时单列更易读。
    private static let twoColumnMinWidth: CGFloat = 940
    /// 双栏模式下右侧上下文栏宽度。
    private static let sideColumnWidth: CGFloat = 320

    private var currentNow: Date {
        let _ = app.now
        return Date()
    }

    private var isTwoColumn: Bool {
        contentWidth >= Self.twoColumnMinWidth
    }

    var body: some View {
        let now = currentNow
        let todayDS = WorkCalendar.dayString(now)

        VStack(spacing: 0) {
            todayTopBar
            Divider().overlay(DS.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    greetingHeader(now: now)
                    TodayQuickCaptureBar(app: app, todayString: todayDS, compact: contentWidth < 520)

                    if isTwoColumn {
                        // 左：要处理的事 + 概览；右：上班状态与上下文。两栏高度大致均衡，避免一侧大片留白。
                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading, spacing: 16) {
                                primaryPanels(now: now, todayString: todayDS)
                                TodayOverviewSection(app: app)
                                quickActionsSection
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)

                            VStack(alignment: .leading, spacing: 16) {
                                TodayWorkStatusCard(app: app, now: now)
                                contextPanels(now: now)
                            }
                            .frame(width: DS.s(Self.sideColumnWidth), alignment: .topLeading)
                        }
                    } else {
                        TodayWorkStatusCard(app: app, now: now)
                        singleColumnPanels(now: now, todayString: todayDS)
                        TodayOverviewSection(app: app)
                        quickActionsSection
                    }
                }
                .frame(maxWidth: 1360, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { width in
                    contentWidth = width
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .scrollIndicators(.automatic)
        }
        .background(DS.canvas)
    }

    // MARK: - 顶栏

    private var todayTopBar: some View {
        HStack(spacing: 10) {
            Text("今天")
                .font(DS.pageTitle)

            Spacer(minLength: 8)

            Button {
                app.commandPalette.show()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(DS.font(12))
                    Text("搜索与命令")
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
        .padding(.leading, sidebarCollapsed ? 120 : 24)
        .padding(.trailing, 24)
        .frame(height: 52)
        .padding(.top, 8)
        .windowTitleBar()
        .animation(MainView.sidebarAnimation, value: sidebarCollapsed)
    }

    // MARK: - 问候与日期

    private func greetingHeader(now: Date) -> some View {
        let cal = app.workCalendar
        let info = cal.dayInfo(now)
        let nextHoliday = cal.nextHoliday(after: now)

        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(app.userProfile.greeting(for: now))
                    .font(DS.font(22, .semibold))
                    .foregroundStyle(DS.text)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(CN.monthDay(now) + " " + CN.weekday(now) + " · 农历" + WorkCalendar.lunarString(now))
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(1)

                    if !info.isWorkday {
                        Tag(info.name ?? "休息日", color: DS.danger)
                    } else if info.kind == .makeupWorkday {
                        Tag("补班", color: DS.warning)
                    }

                    if let nextHoliday {
                        let days = daysBetween(now, nextHoliday.date)
                        if days > 0 {
                            Text("距\(nextHoliday.name) \(days) 天")
                                .monospacedDigit()
                                .foregroundStyle(DS.brand)
                                .lineLimit(1)
                        }
                    }
                }
                .font(DS.font(12.5, .medium))
            }

            Spacer(minLength: 12)

            if let calendarModel = app.calendarModel {
                TodayWeatherPill(model: calendarModel, app: app, now: now)
            }
        }
    }

    // MARK: - 主内容：待办 / 日程 / 日报

    @ViewBuilder
    private func primaryPanels(now: Date, todayString: String) -> some View {
        if app.enabledIDs.contains("todo") {
            TodayTodosCard(app: app, now: now, todayString: todayString)
        }

        if let calendarModel = app.calendarModel, shouldShowMeetingsCard(model: calendarModel, now: now) {
            TodayMeetingsCard(app: app, model: calendarModel, now: now)
        }

        dailyReportPanel(todayString: todayString)

        if !app.enabledIDs.contains("todo"),
           !app.enabledIDs.contains(ZentaoLogPlugin.pluginID),
           app.calendarModel == nil {
            pluginsDisabledPanel
        }
    }

    // MARK: - 上下文：提醒 / 定时任务 / 便签 / Agent

    @ViewBuilder
    private func contextPanels(now: Date) -> some View {
        TodayRemindersCard(app: app)
        if app.scheduler.enabledTaskCount > 0 {
            TodaySchedulerCard(app: app, now: now)
        }
        if app.enabledIDs.contains("scratchpad"), !app.context.scratchpad.notes.isEmpty {
            TodayScratchpadCard(app: app)
        }
        TodayRecentAgentCard(app: app)
    }

    /// 单列模式：按「先处理再查看」的顺序排列，有未读提醒时提到日报之前。
    @ViewBuilder
    private func singleColumnPanels(now: Date, todayString: String) -> some View {
        let hasUnread = app.reminders.history.contains { !$0.isRead }

        if app.enabledIDs.contains("todo") {
            TodayTodosCard(app: app, now: now, todayString: todayString)
        }
        if let calendarModel = app.calendarModel, shouldShowMeetingsCard(model: calendarModel, now: now) {
            TodayMeetingsCard(app: app, model: calendarModel, now: now)
        }
        if hasUnread {
            TodayRemindersCard(app: app)
        }
        dailyReportPanel(todayString: todayString)
        if !app.enabledIDs.contains("todo"),
           !app.enabledIDs.contains(ZentaoLogPlugin.pluginID),
           app.calendarModel == nil {
            pluginsDisabledPanel
        }
        if app.scheduler.enabledTaskCount > 0 {
            TodaySchedulerCard(app: app, now: now)
        }
        if app.enabledIDs.contains("scratchpad"), !app.context.scratchpad.notes.isEmpty {
            TodayScratchpadCard(app: app)
        }
        if !hasUnread {
            TodayRemindersCard(app: app)
        }
        TodayRecentAgentCard(app: app)
    }

    @ViewBuilder
    private func dailyReportPanel(todayString: String) -> some View {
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
    }

    private var pluginsDisabledPanel: some View {
        DSCard(padding: 16) {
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

    private func shouldShowMeetingsCard(model: CalendarModel, now: Date) -> Bool {
        if !model.meetings.events(on: now).isEmpty { return true }
        return app.settings[MeetingKeys.systemCalendarEnabled]
            || app.settings[MeetingKeys.dingtalkCalendarEnabled]
    }

    // MARK: - 快捷操作（自动换行，不再横向滚动隐藏）

    @ViewBuilder
    private var quickActionsSection: some View {
        let actions = app.enabledPlugins.flatMap(\.quickActions)
        if !actions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                TodaySectionLabel("快捷操作")
                TodayFlowLayout(spacing: 8) {
                    ForEach(actions) { action in
                        Button {
                            action.action()
                        } label: {
                            Label(action.title, systemImage: action.systemImage)
                                .font(DS.font(12.5))
                        }
                        .buttonStyle(.dsChip)
                    }
                }
            }
        }
    }
}

// MARK: - 通用：日期差 / 分区标题 / 面板 / 列表行

private func daysBetween(_ from: Date, _ to: Date) -> Int {
    let calendar = Calendar.current
    return calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: to)).day ?? 0
}

/// 卡片外的小节标题（概览、快捷操作）。
private struct TodaySectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(DS.font(12.5, .semibold))
            .foregroundStyle(DS.textSecondary)
    }
}

/// 今日页统一的卡片面板：图标 + 标题 + 计数徽标 + 右侧操作，下面是内容。
private struct TodayPanel<Accessory: View, Content: View>: View {
    let title: String
    let systemImage: String
    var tint: Color = DS.textSecondary
    var badge: String?
    var badgeColor: Color = DS.textSecondary
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        DSCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: systemImage)
                        .font(DS.font(12.5, .semibold))
                        .foregroundStyle(tint)
                        .frame(width: DS.s(16))
                    Text(title)
                        .font(DS.font(13.5, .semibold))
                        .foregroundStyle(DS.text)
                        .lineLimit(1)
                    if let badge {
                        Text(badge)
                            .font(DS.font(11.5, .medium))
                            .monospacedDigit()
                            .foregroundStyle(badgeColor)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 2) {
                        accessory
                    }
                    .font(DS.font(12.5))
                    .lineLimit(1)
                    .fixedSize()
                }
                .frame(minHeight: DS.s(26))

                content
            }
        }
    }
}

/// 面板内的空状态单行提示。
private struct TodayEmptyLine: View {
    let text: String
    var systemImage: String = "checkmark.circle"
    var tint: Color = DS.textTertiary

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(DS.font(12))
                .foregroundStyle(tint)
            Text(text)
                .font(DS.caption)
                .foregroundStyle(DS.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}

/// 面板内的列表行容器：默认无底色，悬停时高亮，整行可点。
private struct TodayRowBackground: ViewModifier {
    var highlighted = false
    var tint: Color = DS.brand
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                highlighted ? tint.opacity(0.09) : (hovering ? DS.hover : .clear),
                in: .rect(cornerRadius: 8)
            )
            .contentShape(.rect)
            .onHover { hovering = $0 }
    }
}

private extension View {
    func todayRow(highlighted: Bool = false, tint: Color = DS.brand) -> some View {
        modifier(TodayRowBackground(highlighted: highlighted, tint: tint))
    }
}

/// 简单流式布局：子视图按行排列，放不下自动换行。
private struct TodayFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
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
                        .symbolRenderingMode(.multicolor)
                        .font(DS.font(22, .medium))

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(Int(weather.temperature.rounded()))°")
                                .font(DS.font(17, .semibold))
                                .monospacedDigit()
                                .foregroundStyle(DS.text)
                            Text("\(weather.city) · \(weather.text)")
                                .font(DS.font(12, .medium))
                                .foregroundStyle(DS.textSecondary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 6) {
                            if let todayDay {
                                Text("\(Int(todayDay.low.rounded()))°~\(Int(todayDay.high.rounded()))°")
                                    .monospacedDigit()
                            }
                            if let aqi = weather.aqi, let category = weather.resolvedAQICategory {
                                Text("空气 \(aqi) \(category)")
                            }
                        }
                        .font(DS.font(11))
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(hovering ? DS.hover : .clear, in: .rect(cornerRadius: 10))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("打开万年历查看未来天气与日程")
        } else {
            Button {
                app.openSettings(page: CalendarPlugin.settingsWeatherID)
            } label: {
                Label("配置天气城市", systemImage: "cloud.sun")
                    .font(DS.font(12.5))
            }
            .buttonStyle(.dsGhost)
        }
    }
}

// MARK: - 上班进度与考勤

private struct TodayWorkStatusCard: View {
    let app: AppModel
    let now: Date

    var body: some View {
        let cal = app.workCalendar
        let info = cal.dayInfo(now)
        let ot = cal.overtimeHours(on: now)
        let hasSchedule = cal.hasActiveWorkSchedule(on: now)
        let clockIn = cal.clockIn(on: now)
        let anomalies = cal.attendanceAnomalies(on: now, now: now)

        DSCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: hasSchedule ? "briefcase.fill" : "cup.and.saucer.fill")
                        .font(DS.font(12.5))
                        .foregroundStyle(hasSchedule ? (ot > 0 ? .purple : DS.brand) : DS.toggle)
                    Text(statusTitle(info: info, ot: ot))
                        .font(DS.font(13.5, .semibold))
                        .foregroundStyle(DS.text)
                        .lineLimit(1)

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
                            if cal.isSyncingAttendance {
                                ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(DS.font(12))
                            }
                        }
                        .buttonStyle(.dsGhost)
                        .disabled(cal.isSyncingAttendance)
                        .help("从钉钉同步今日打卡")
                    }

                    overtimeMenu(cal: cal, ot: ot, isWorkday: info.isWorkday)
                }

                if hasSchedule {
                    workProgress(cal: cal, ot: ot, clockIn: clockIn)
                } else {
                    offDayContent(cal: cal, clockIn: clockIn)
                }

                if !anomalies.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(DS.font(11.5))
                        Text(anomalies.map(\.displayName).joined(separator: " · "))
                            .font(DS.caption)
                            .lineLimit(1)
                    }
                    .foregroundStyle(DS.warning)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DS.warning.opacity(0.09), in: .rect(cornerRadius: 8))
                }
            }
        }
    }

    /// 加班相关操作收进一个菜单：快捷时长 / 自定义 / 清除。
    private func overtimeMenu(cal: WorkCalendar, ot: Double, isWorkday: Bool) -> some View {
        let presets: [Double] = isWorkday ? [1, 2, 3, 4] : [2, 4, 6, 8]
        return Menu {
            Section(isWorkday ? "今天加班" : "休息日加班") {
                ForEach(presets, id: \.self) { hours in
                    Button {
                        cal.toggleOvertimeHours(hours, on: now)
                    } label: {
                        if abs(ot - hours) < 0.01 {
                            Label("+\(WorkCalendar.hoursText(hours)) 小时", systemImage: "checkmark")
                        } else {
                            Text("+\(WorkCalendar.hoursText(hours)) 小时")
                        }
                    }
                }
            }
            Divider()
            Button("自定义加班…") {
                app.showOvertimeEditorSheet = true
            }
            if ot > 0 {
                Button("清除今日加班", role: .destructive) {
                    cal.setOvertimeHours(0, on: now)
                }
            }
        } label: {
            Label(ot > 0 ? "加班 +\(WorkCalendar.hoursText(ot))h" : "加班", systemImage: "moon.zzz")
                .font(DS.font(12.5))
        }
        .menuStyle(.button)
        .buttonStyle(.dsSecondary)
        .fixedSize()
        .help("设置今天的加班时长")
    }

    private func statusTitle(info: DayInfo, ot: Double) -> String {
        if info.isWorkday { return "今天上班" }
        if ot > 0 { return "\(info.name ?? "休息日")加班" }
        return info.name ?? "今天休息"
    }

    @ViewBuilder
    private func workProgress(cal: WorkCalendar, ot: Double, clockIn: Date?) -> some View {
        let end = cal.effectiveWorkEnd(on: now)
        let clockOut = cal.clockOut(on: now)
        let progress = cal.workProgress(on: now) ?? 0
        let finished = end.map { $0 <= now } ?? true
        let clamped = min(1, max(0, finished ? 1 : progress))
        let accent: Color = ot > 0 ? .purple : (finished ? DS.success : DS.brand)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let end, end > now {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("距下班")
                            .font(DS.font(13, .medium))
                            .foregroundStyle(DS.textSecondary)
                        Text(remainingTimeText(to: end, from: now))
                            .font(DS.font(24, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(DS.text)
                            .contentTransition(.numericText())
                    }
                } else {
                    Text(clockOut != nil ? "已下班打卡，辛苦了" : "已到下班时间，辛苦了")
                        .font(DS.font(20, .semibold))
                        .foregroundStyle(DS.text)
                }

                Spacer(minLength: 8)

                Text("\(Int((clamped * 100).rounded()))%")
                    .font(DS.font(14, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
            }

            GeometryReader { geo in
                let fillWidth = clamped > 0 ? max(6, geo.size.width * clamped) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(DS.well)
                    Capsule().fill(accent).frame(width: fillWidth)
                }
            }
            .frame(height: 6)
            .animation(.easeOut(duration: 0.3), value: clamped)

            TodayFlowLayout(spacing: 14) {
                Label(
                    clockIn.map { "上班打卡 \(WorkCalendar.hmText($0))" } ?? "上班 \(cal.onWorkTimeText(on: now))",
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
            .lineLimit(1)
        }
    }

    private func offDayContent(cal: WorkCalendar, clockIn: Date?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let clockIn {
                Text("已打卡 \(WorkCalendar.hmText(clockIn))")
                    .font(DS.font(20, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(DS.text)
                Text("计划加班的话，点右上角「加班」设置时长即可开启下班倒计时。")
                    .font(DS.caption)
                    .foregroundStyle(DS.textSecondary)
            } else {
                Text("好好休息，今天不用打卡")
                    .font(DS.font(18, .semibold))
                    .foregroundStyle(DS.text)
                Text("临时要加班？点右上角「加班」选择时长。")
                    .font(DS.caption)
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }
}

// MARK: - 一句话快捷录入

private enum TodayCaptureMode: String, CaseIterable, Identifiable {
    case todo
    case dailyLog
    case note
    case agent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .todo: "待办"
        case .dailyLog: "日报"
        case .note: "便签"
        case .agent: "Agent"
        }
    }

    var systemImage: String {
        switch self {
        case .todo: "checklist"
        case .dailyLog: "square.and.pencil"
        case .note: "note.text"
        case .agent: "sparkles"
        }
    }

    var placeholder: String {
        switch self {
        case .todo: "添加今日待办，如：下午 4 点前完成接口联调"
        case .dailyLog: "说一句今天做了什么，自动写入禅道日报草稿"
        case .note: "记一条随手便签，稍后可转待办或日报"
        case .agent: "向 Agent 提问或交代任务，回车后打开对话"
        }
    }

    var submitTitle: String {
        self == .agent ? "发送" : "记录"
    }
}

private struct TodayQuickCaptureBar: View {
    let app: AppModel
    let todayString: String
    /// 窄宽度下模式切换只显示图标。
    var compact = false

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

    private var canSubmit: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSubmitting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                modeSwitcher

                TextField(activeMode.placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(DS.font(13.5))
                    .focused($focused)
                    .onSubmit { Task { await submit() } }
                    .frame(maxWidth: .infinity)

                Button {
                    Task { await submit() }
                } label: {
                    if isSubmitting {
                        ProgressView().controlSize(.small)
                            .frame(minWidth: 40)
                    } else {
                        Text(activeMode.submitTitle)
                            .frame(minWidth: 40)
                    }
                }
                .buttonStyle(.dsPrimary)
                .disabled(!canSubmit)
            }
            .padding(.leading, 5)
            .padding(.trailing, 5)
            .padding(.vertical, 5)
            .background(DS.card, in: .rect(cornerRadius: DS.radius))
            .overlay {
                RoundedRectangle(cornerRadius: DS.radius)
                    .strokeBorder(focused ? DS.brand.opacity(0.6) : DS.borderStrong, lineWidth: focused ? 1.5 : 1)
            }
            .animation(.easeOut(duration: 0.15), value: focused)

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
                    }
                    .buttonStyle(.dsGhost)
                }
                .foregroundStyle(feedback.isError ? DS.danger : DS.success)
                .padding(.horizontal, 6)
            }
        }
    }

    private var modeSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(availableModes) { item in
                let selected = activeMode == item
                Button {
                    mode = item
                    feedback = nil
                    focused = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.systemImage)
                            .font(DS.font(12))
                        if !compact {
                            Text(item.title)
                                .font(DS.font(12.5, selected ? .semibold : .regular))
                        }
                    }
                    .foregroundStyle(selected ? DS.text : DS.textSecondary)
                    .padding(.horizontal, compact ? 8 : 9)
                    .frame(height: DS.s(28))
                    .background(selected ? DS.card : .clear, in: .rect(cornerRadius: 7))
                    .shadow(color: selected ? .black.opacity(0.08) : .clear, radius: 1, y: 0.5)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("切换到「\(item.title)」")
            }
        }
        .padding(2)
        .background(DS.well, in: .rect(cornerRadius: 9))
        .fixedSize()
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

// MARK: - 今日待办

private struct TodayTodosCard: View {
    let app: AppModel
    let now: Date
    let todayString: String

    @State private var showCompleted = true

    private static let visibleLimit = 8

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

    private var unscheduledCount: Int {
        todos.items.filter { !$0.isCompleted && ($0.dueDate?.isEmpty ?? true) }.count
    }

    var body: some View {
        let all = relevantTodos
        let completedCount = all.filter(\.isCompleted).count
        let overdueCount = all.filter { $0.isOverdue(todayString: todayString) }.count
        let shown = (showCompleted ? all : all.filter { !$0.isCompleted })
        let canLog = app.enabledIDs.contains(ZentaoLogPlugin.pluginID)

        TodayPanel(
            title: "今日待办",
            systemImage: "checklist",
            tint: DS.brand,
            badge: all.isEmpty ? nil : "\(completedCount)/\(all.count)",
            badgeColor: completedCount == all.count ? DS.success : DS.textTertiary
        ) {
            if overdueCount > 0 {
                Tag("逾期 \(overdueCount)", color: DS.danger)
                    .padding(.trailing, 4)
            }
            if completedCount > 0 {
                Button(showCompleted ? "隐藏已完成" : "显示已完成") {
                    showCompleted.toggle()
                }
                .buttonStyle(.dsGhost)
            }
            Button {
                app.open(plugin: "todo")
            } label: {
                Image(systemName: "arrow.up.right")
            }
            .buttonStyle(.dsGhost)
            .help("打开待办")
        } content: {
            if all.isEmpty {
                TodayEmptyLine(
                    text: "今天没有到期待办。在上方输入框选「待办」即可快速添加。",
                    tint: DS.success
                )
            } else if all.count > 0 && completedCount == all.count && !showCompleted {
                TodayEmptyLine(text: "今日待办已全部完成 🎉", tint: DS.success)
            } else {
                VStack(spacing: 1) {
                    ForEach(shown.prefix(Self.visibleLimit)) { item in
                        TodayTodoRow(
                            item: item,
                            todayString: todayString,
                            canLogToZentao: canLog,
                            onToggle: { todos.toggleCompleted(id: item.id, now: now) },
                            onLogToDaily: {
                                if app.context.appendDailyLogDraft?(item.title, item.estimatedHours, now) == true {
                                    todos.markLogged(id: item.id, dateString: todayString)
                                }
                            },
                            onOpen: { app.open(plugin: "todo") }
                        )
                    }
                }
            }

            let hiddenCount = max(0, shown.count - Self.visibleLimit)
            if hiddenCount > 0 || unscheduledCount > 0 {
                HStack(spacing: 10) {
                    if hiddenCount > 0 {
                        Button("还有 \(hiddenCount) 条 →") { app.open(plugin: "todo") }
                            .buttonStyle(.dsGhost)
                    }
                    if unscheduledCount > 0 {
                        Button("\(unscheduledCount) 条未安排日期 →") { app.open(plugin: "todo") }
                            .buttonStyle(.dsGhost)
                    }
                    Spacer()
                }
                .font(DS.font(12))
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
    let onOpen: () -> Void
    @State private var hovering = false

    var body: some View {
        let overdue = item.isOverdue(todayString: todayString)
        let logged = item.loggedDate == todayString

        HStack(spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(DS.font(17))
                    .foregroundStyle(item.isCompleted ? DS.success : (overdue ? DS.danger : DS.textTertiary))
                    .frame(width: DS.s(24), height: DS.s(24))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(item.isCompleted ? "标记为未完成" : "标记完成")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(DS.font(13.5, item.isCompleted ? .regular : .medium))
                        .strikethrough(item.isCompleted, color: DS.textTertiary)
                        .foregroundStyle(item.isCompleted ? DS.textTertiary : DS.text)
                        .lineLimit(1)

                    if item.priorityLevel != .normal, !item.isCompleted {
                        Tag(item.priorityLevel.displayName, color: item.priorityLevel.tint)
                    }
                    if overdue, let due = item.dueDate {
                        Tag("逾期 \(due)", color: DS.danger)
                    }
                }

                if !item.notes.isEmpty, !item.isCompleted {
                    Text(item.notes)
                        .font(DS.font(11.5))
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if logged {
                Tag("已入日报", color: DS.success)
            } else if canLogToZentao, hovering {
                Button {
                    onLogToDaily()
                } label: {
                    Label("转日报", systemImage: "arrow.turn.down.right")
                        .font(DS.font(12))
                }
                .buttonStyle(.dsGhost)
            } else {
                Text("\(WorkCalendar.hoursText(item.estimatedHours))h")
                    .font(DS.font(11.5))
                    .monospacedDigit()
                    .foregroundStyle(DS.textTertiary)
            }
        }
        .todayRow()
        .onHover { hovering = $0 }
        .contextMenu {
            Button(item.isCompleted ? "标记为未完成" : "标记完成", action: onToggle)
            if canLogToZentao, !logged {
                Button("转入今日日报", action: onLogToDaily)
            }
            Divider()
            Button("在待办中打开", action: onOpen)
        }
    }
}

// MARK: - 今日日程 / 会议

private struct TodayMeetingsCard: View {
    let app: AppModel
    let model: CalendarModel
    let now: Date
    @State private var refreshing = false

    private var events: [MeetingEvent] {
        model.meetings.events(on: now)
    }

    var body: some View {
        let events = self.events
        let upcoming = events.filter { $0.isAllDay || $0.endDate > now }.count

        TodayPanel(
            title: "今日日程",
            systemImage: "calendar",
            tint: .blue,
            badge: events.isEmpty ? nil : (upcoming > 0 ? "\(upcoming) 场待开" : "已全部结束"),
            badgeColor: DS.textTertiary
        ) {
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
                }
            }
            .buttonStyle(.dsGhost)
            .disabled(refreshing)
            .help("刷新今日系统日历与钉钉会议")

            Button {
                app.open(plugin: CalendarPlugin.pluginID)
            } label: {
                Image(systemName: "arrow.up.right")
            }
            .buttonStyle(.dsGhost)
            .help("打开万年历")
        } content: {
            if events.isEmpty {
                TodayEmptyLine(text: "今天没有会议或日程安排。", systemImage: "calendar.badge.checkmark")
            } else {
                VStack(spacing: 1) {
                    ForEach(events) { event in
                        TodayMeetingRow(
                            event: event,
                            now: now,
                            canLog: app.enabledIDs.contains(ZentaoLogPlugin.pluginID),
                            onLog: { _ = model.logMeeting(event, on: now) }
                        )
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
    @State private var hovering = false

    private var isEnded: Bool {
        !event.isAllDay && event.endDate <= now
    }

    var body: some View {
        let ongoing = event.isOngoing(at: now)
        let minsUntil = event.minutesUntilStart(from: now)
        let soon = !isEnded && !ongoing && minsUntil > 0 && minsUntil <= 60
        let accent: Color = ongoing ? DS.brand : (soon ? DS.warning : (isEnded ? DS.textTertiary : .blue))

        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(accent.opacity(isEnded ? 0.35 : 1))
                .frame(width: 3, height: DS.s(30))

            VStack(alignment: .leading, spacing: 1) {
                if event.isAllDay {
                    Text("全天")
                        .font(DS.font(12, .medium))
                } else {
                    Text(WorkCalendar.hmText(event.startDate))
                        .font(DS.font(12.5, .semibold))
                    Text(WorkCalendar.hmText(event.endDate))
                        .font(DS.font(11))
                        .foregroundStyle(DS.textTertiary)
                }
            }
            .monospacedDigit()
            .foregroundStyle(isEnded ? DS.textTertiary : DS.text)
            .frame(width: DS.s(40), alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(event.title)
                        .font(DS.font(13.5, .medium))
                        .foregroundStyle(isEnded ? DS.textTertiary : DS.text)
                        .lineLimit(1)

                    if ongoing {
                        Tag("进行中", color: DS.brand)
                    } else if soon {
                        Tag("\(minsUntil) 分钟后", color: DS.warning)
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
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label("入会", systemImage: "video.fill")
                        .font(DS.font(12.5, .medium))
                }
                .buttonStyle(.dsPrimary)
            }

            if canLog, loggedFeedback {
                Tag("已入草稿", color: DS.success)
            } else if canLog, hovering {
                Button {
                    onLog()
                    loggedFeedback = true
                } label: {
                    Label("转日报", systemImage: "arrow.turn.down.right")
                        .font(DS.font(12))
                }
                .buttonStyle(.dsGhost)
            }
        }
        .todayRow(highlighted: ongoing)
        .onHover { hovering = $0 }
        .contextMenu {
            if let url = event.meetingURL {
                Button("打开会议链接") { NSWorkspace.shared.open(url) }
            }
            if canLog {
                Button("转入今日日报草稿") {
                    onLog()
                    loggedFeedback = true
                }
                .disabled(loggedFeedback)
            }
        }
    }
}

// MARK: - 消息提醒

private struct TodayRemindersCard: View {
    let app: AppModel

    private var unreadRecords: [ReminderHistoryRecord] {
        app.reminders.history.filter { !$0.isRead }
    }

    private var displayRecords: [ReminderHistoryRecord] {
        if !unreadRecords.isEmpty {
            return Array(unreadRecords.prefix(4))
        }
        return Array(app.reminders.history.filter { Calendar.current.isDateInToday($0.createdAt) }.prefix(3))
    }

    var body: some View {
        let unread = unreadRecords
        TodayPanel(
            title: "消息提醒",
            systemImage: unread.isEmpty ? "bell" : "bell.badge",
            tint: unread.isEmpty ? DS.textSecondary : DS.danger,
            badge: unread.isEmpty ? nil : "\(unread.count) 未读",
            badgeColor: DS.danger
        ) {
            if !unread.isEmpty {
                Button("全部已读") {
                    app.reminders.markAllRead()
                }
                .buttonStyle(.dsGhost)
            }
            Button {
                app.open(plugin: AppModel.remindersID)
            } label: {
                Image(systemName: "arrow.up.right")
            }
            .buttonStyle(.dsGhost)
            .help("打开提醒中心")
        } content: {
            if displayRecords.isEmpty {
                TodayEmptyLine(text: "没有未读或今日提醒", systemImage: "bell.slash")
            } else {
                VStack(spacing: 1) {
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
                                    .padding(.top, 6)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(record.title)
                                            .font(DS.font(12.5, .medium))
                                            .foregroundStyle(DS.text)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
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
                            .todayRow()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// MARK: - 定时任务

private struct TodaySchedulerCard: View {
    let app: AppModel
    let now: Date

    var body: some View {
        let upcoming = app.scheduler.nextUpcomingTask(now: now)
        let counts = app.scheduler.todayRunCounts(now: now)

        TodayPanel(
            title: "定时任务",
            systemImage: "clock.badge.checkmark",
            tint: .orange,
            badge: "\(app.scheduler.enabledTaskCount) 个启用",
            badgeColor: DS.textTertiary
        ) {
            Button {
                app.open(plugin: TaskScheduler.schedulerPluginID)
            } label: {
                Image(systemName: "arrow.up.right")
            }
            .buttonStyle(.dsGhost)
            .help("管理定时任务")
        } content: {
            if let upcoming {
                let isRunning = app.scheduler.runningTaskIDs.contains(upcoming.task.id)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(upcoming.task.name)
                            .font(DS.font(13, .medium))
                            .lineLimit(1)
                        Text("下次 \(CN.time(upcoming.fireAt)) · \(remainingTimeText(to: upcoming.fireAt, from: now))后")
                            .font(DS.font(11.5))
                            .monospacedDigit()
                            .foregroundStyle(DS.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button {
                        Task { await app.scheduler.runNow(taskID: upcoming.task.id) }
                    } label: {
                        if isRunning {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "play.fill")
                        }
                    }
                    .buttonStyle(.dsGhost)
                    .disabled(isRunning)
                    .help("立即运行")
                }
                .todayRow()
            } else {
                TodayEmptyLine(text: "今日暂无待触发的任务", systemImage: "moon.zzz")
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
                .padding(.horizontal, 8)
            }
        }
    }
}

// MARK: - 随手便签

private struct TodayScratchpadCard: View {
    let app: AppModel
    @State private var copiedID: String?

    var body: some View {
        let notes = Array(app.context.scratchpad.notes.prefix(3))
        TodayPanel(
            title: "随手便签",
            systemImage: "note.text",
            tint: DS.brand,
            badge: "\(app.context.scratchpad.notes.count)",
            badgeColor: DS.textTertiary
        ) {
            Button {
                app.open(plugin: "scratchpad")
            } label: {
                Image(systemName: "arrow.up.right")
            }
            .buttonStyle(.dsGhost)
            .help("打开随手便签")
        } content: {
            VStack(spacing: 1) {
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
                            .contentShape(.rect)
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
                    .todayRow()
                }
            }
        }
    }
}

// MARK: - 最近 Agent 对话

private struct TodayRecentAgentCard: View {
    let app: AppModel

    private var recentThreads: [ChatThread] {
        Array(app.chat.threads.prefix(3))
    }

    var body: some View {
        TodayPanel(
            title: "Agent",
            systemImage: "sparkles",
            tint: DS.toggle
        ) {
            Button {
                app.openAgent(startNewThread: true)
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.dsGhost)
            .help("新建对话")
            Button {
                app.open(plugin: AppModel.agentID)
            } label: {
                Image(systemName: "arrow.up.right")
            }
            .buttonStyle(.dsGhost)
            .help("进入 Agent 对话页")
        } content: {
            if app.chat.workbenchBridgeEnabled {
                Button {
                    app.openAgent(
                        withPrompt: "帮我查看今天的考勤打卡、待办事项和禅道日报状态，并给出接下来的工作建议",
                        startNewThread: true
                    )
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(DS.font(12))
                            .foregroundStyle(DS.brand)
                        Text("盘点今日待办与工时")
                            .font(DS.font(12.5, .medium))
                            .foregroundStyle(DS.text)
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(DS.font(10.5))
                            .foregroundStyle(DS.textTertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(DS.brand.opacity(0.08), in: .rect(cornerRadius: 8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }

            if recentThreads.isEmpty {
                TodayEmptyLine(text: "还没有对话，在上方输入框选「Agent」即可开始。", systemImage: "bubble.left")
            } else {
                VStack(spacing: 1) {
                    ForEach(recentThreads) { thread in
                        let isRunning = app.chat.isRunning(thread.id)
                        Button {
                            app.openAgentThread(thread.id)
                        } label: {
                            HStack(spacing: 8) {
                                Group {
                                    if isRunning {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: thread.isPinned ? "pin.fill" : "bubble.left")
                                            .font(DS.font(11.5))
                                            .foregroundStyle(thread.isPinned ? DS.brand : DS.textTertiary)
                                    }
                                }
                                .frame(width: 14, height: 14)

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
                                Spacer(minLength: 4)
                            }
                            .todayRow()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// MARK: - 工作台概览（插件指标）

private struct TodayOverviewSection: View {
    let app: AppModel

    /// 今日页已有专属面板的指标不再重复展示。
    private var cards: [HomeCard] {
        var excludedIDs: Set<String> = ["calendar.weather", "todo.today", "scheduler.next", "scratchpad.notes"]
        if app.enabledIDs.contains(ZentaoLogPlugin.pluginID) {
            excludedIDs.insert("zentao.today")
        }
        return app.enabledPlugins
            .flatMap(\.homeCards)
            .filter { !excludedIDs.contains($0.id) }
    }

    var body: some View {
        let cards = self.cards
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                TodaySectionLabel("工作台概览")
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: DS.s(150)), spacing: 10)],
                    alignment: .leading,
                    spacing: 10
                ) {
                    ForEach(cards) { card in
                        OverviewMetricTile(card: card)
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
                    .font(DS.font(16, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(DS.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(card.detail() ?? " ")
                    .font(DS.font(11))
                    .foregroundStyle(DS.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.card, in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(hovering && card.action != nil ? DS.borderStrong : DS.border)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(card.action == nil)
        .onHover { hovering = $0 }
    }
}
