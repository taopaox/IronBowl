import AppKit
import IronBowlKit
import Observation
import SwiftUI

/// 菜单栏独立 Logo 状态栏项：右下角显示未读提醒数，支持自定义左键点击动作与右键快捷面板。
@MainActor
final class LogoStatusItemController: NSObject, NSPopoverDelegate {
    private static let cachedMenuBarIcon: NSImage? = NSImage(named: "MenuBarIcon")

    private let app: AppModel
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var appearanceObservation: NSKeyValueObservation?
    private var isStopped = false

    init(app: AppModel) {
        self.app = app
        super.init()
    }

    func start() {
        guard statusItem == nil else { return }
        isStopped = false
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "IronBowlLogoStatusItem"
        if let button = item.button {
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.renderButton()
                }
            }
        }
        statusItem = item
        observeAndRender()
    }

    func stop() {
        isStopped = true
        closePopover()
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    private func observeAndRender() {
        guard !isStopped else { return }
        withObservationTracking {
            _ = app.reminders.unreadCount
            _ = app.menuBarLogoShowUnreadBadge
            _ = app.menuBarLogoClickAction
            _ = app.appearance
            renderButton()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeAndRender()
            }
        }
    }

    private func renderButton() {
        guard let button = statusItem?.button else { return }
        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let unread = app.reminders.unreadCount
        let badgeCount = app.menuBarLogoShowUnreadBadge ? unread : 0
        button.image = MenuBarCardRenderer.renderLogoBadgeImage(
            iconImage: Self.cachedMenuBarIcon,
            unreadCount: badgeCount,
            isDark: isDark
        )
        let primary = app.menuBarLogoClickAction
        let secondaryTitle = primary == .openMenuPanel ? "打开 / 收起首页" : "打开快捷面板"
        let unreadLine = unread > 0 ? "未读提醒 \(unread) 条\n" : ""
        button.toolTip = "\(AppBrand.name)\n\(unreadLine)左键：\(primary.displayName)\n右键 / ⌥+左键：\(secondaryTitle)"
    }

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightOrOption = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
            || event?.modifierFlags.contains(.option) == true

        MenuBarPopoverController.dismiss()

        let primary = app.menuBarLogoClickAction
        if isRightOrOption {
            if primary == .openMenuPanel {
                closePopover()
                app.performMenuBarLogoAction(.toggleHome, togglePopover: {})
            } else {
                togglePopover()
            }
            return
        }

        if primary == .openMenuPanel {
            togglePopover()
        } else {
            closePopover()
            app.performMenuBarLogoAction(primary) { [weak self] in
                self?.togglePopover()
            }
        }
    }

    func togglePopover() {
        if let popover, popover.isShown {
            closePopover()
            return
        }
        guard let button = statusItem?.button else { return }
        let popover = ensurePopover()
        popover.appearance = NSApp.appearance
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func closePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
        }
        clearButtonHighlight()
    }

    private func ensurePopover() -> NSPopover {
        if let popover { return popover }
        let p = NSPopover()
        p.behavior = .transient
        p.animates = true
        p.delegate = self
        let panelView = MenuPanel(app: app)
            .environment(\.dismissMenuBarPopover, MenuBarPopoverDismissAction { [weak self] in
                self?.closePopover()
            })
        let hosting = NSHostingController(rootView: panelView)
        hosting.sizingOptions = [.preferredContentSize]
        p.contentViewController = hosting
        popover = p
        return p
    }

    func popoverDidClose(_ notification: Notification) {
        clearButtonHighlight()
    }

    private func clearButtonHighlight() {
        guard let button = statusItem?.button else { return }
        if button.isHighlighted {
            button.highlight(false)
        }
        if button.state != .off {
            button.state = .off
        }
    }
}

/// 菜单栏右侧的双行微缩仪表卡（不绘制重复 Logo）。
struct MenuBarLabel: View {
    let app: AppModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // 注意：这里不能用 TimelineView，会让状态栏按钮不停重绘。时间刷新靠 AppModel.now 的定时器。
        Image(nsImage: MenuBarCardRenderer.renderImage(
            segments: app.menuBarCardSegments,
            showIcon: false,
            isDark: colorScheme == .dark
        ))
    }
}

/// 点菜单栏图标弹出的卡片式快捷面板。
struct MenuPanel: View {
    let app: AppModel
    @Environment(\.dismissMenuBarPopover) private var dismissMenuBarPopover

    private func runAndDismiss(_ action: () -> Void) {
        dismissMenuBarPopover()
        action()
    }

    var body: some View {
        let _ = app.now
        let now = Date()
        let cards = orderedStatusCards()
        let shortcuts = shortcutEntries()

        VStack(alignment: .leading, spacing: 12) {
            header(now: now)

            DSSloganView(style: .banner)
                .padding(.horizontal, 2)

            MenuWorkHeroCard(app: app, now: now) {
                runAndDismiss { app.open(plugin: AppModel.homeID) }
            }

            if !cards.isEmpty {
                statusCardGrid(cards)
            }

            if !shortcuts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("快捷入口")
                        .font(DS.font(11.5, .medium))
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, 2)

                    let columnCount = shortcutColumnCount(for: shortcuts.count)
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount),
                        spacing: 8
                    ) {
                        ForEach(shortcuts) { entry in
                            MenuShortcutTile(entry: entry) {
                                runAndDismiss {
                                    app.plugin(entry.id)?.onSidebarSelect()
                                    app.open(plugin: entry.id)
                                }
                            }
                        }
                    }
                }
            }

            footer
        }
        .padding(14)
        .frame(width: DS.s(360))
        .background(DS.groupBackground)
        .id(app.fontScale)
        .environment(\.locale, CN.locale)
    }

    // MARK: - 顶部品牌与日期栏

    private func header(now: Date) -> some View {
        let info = app.workCalendar.dayInfo(now)
        return HStack(alignment: .center, spacing: 10) {
            Image("AppLogo")
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: DS.s(30), height: DS.s(30))

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 6) {
                    Text("饭碗").font(DS.font(14.5, .semibold))
                    Text(Bundle.main.displayVersion)
                        .font(DS.font(10.5, .medium))
                        .monospacedDigit()
                        .foregroundStyle(DS.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(DS.card, in: .capsule)
                        .overlay { Capsule().strokeBorder(DS.border) }
                        .help("当前版本 \(Bundle.main.fullVersion)")
                }

                HStack(spacing: 5) {
                    Text(CN.monthDay(now) + " " + CN.weekday(now) + " · " + WorkCalendar.lunarString(now))
                        .font(DS.font(11.5))
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(1)
                    if !info.isWorkday { Tag(info.name ?? "休", color: DS.danger) }
                    if info.kind == .makeupWorkday { Tag("补班", color: DS.warning) }
                }
            }

            Spacer(minLength: 4)

            MenuHeaderWorkspaceButton {
                runAndDismiss { app.open(plugin: AppModel.homeID) }
            }
        }
    }

    // MARK: - 今日概览状态卡片网格

    @ViewBuilder
    private func statusCardGrid(_ cards: [HomeCard]) -> some View {
        if cards.count == 1, let card = cards.first {
            MenuStatusCard(card: card) {
                runAndDismiss { (card.action ?? { app.open(plugin: AppModel.homeID) })() }
            }
        } else {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(cards) { card in
                    MenuStatusCard(card: card) {
                        runAndDismiss { (card.action ?? { app.open(plugin: AppModel.homeID) })() }
                    }
                }
            }
        }
    }

    private func orderedStatusCards() -> [HomeCard] {
        let all = app.enabledPlugins.flatMap(\.homeCards)
        let priority = ["zentao.today", "calendar.weather", "scheduler.next", "report.weekly"]
        var picked: [HomeCard] = []
        var seen = Set<String>()
        for id in priority {
            if let match = all.first(where: { $0.id == id }), seen.insert(match.id).inserted {
                picked.append(match)
            }
        }
        for card in all where picked.count < 4 {
            if seen.insert(card.id).inserted {
                picked.append(card)
            }
        }
        return picked
    }

    // MARK: - 快捷入口数据

    private func shortcutEntries() -> [ShortcutEntry] {
        let unreadCount = app.reminders.unreadCount
        let runningAgentCount = app.chat.runningThreadIDs.count
        var entries = [
            ShortcutEntry(
                id: AppModel.homeID,
                title: "今天",
                systemImage: "house",
                tint: DS.brand,
                badge: nil
            ),
            ShortcutEntry(
                id: AppModel.agentID,
                title: "Agent",
                systemImage: "bubble.left.and.bubble.right",
                tint: DS.toggle,
                badge: runningAgentCount > 0 ? SidebarBadge(runningAgentCount == 1 ? "运行中" : "\(runningAgentCount) 运行中", color: DS.toggle) : nil
            ),
            ShortcutEntry(
                id: AppModel.remindersID,
                title: "消息提醒",
                systemImage: unreadCount > 0 ? "bell.badge" : "bell",
                tint: .red,
                badge: unreadCount > 0 ? SidebarBadge("\(unreadCount) 条未读", color: DS.danger) : nil
            ),
        ]
        for plugin in app.enabledPlugins where !plugin.isComingSoon {
            entries.append(
                ShortcutEntry(
                    id: plugin.id,
                    title: plugin.sidebarTitle,
                    systemImage: plugin.systemImage,
                    tint: Self.shortcutTint(for: plugin.id),
                    badge: plugin.sidebarBadge
                )
            )
        }
        return entries
    }

    private func shortcutColumnCount(for count: Int) -> Int {
        if count <= 3 { return max(1, count) }
        if count == 4 { return 4 }
        if count <= 6 { return 3 }
        return 4
    }

    private static func shortcutTint(for pluginID: String) -> Color {
        switch pluginID {
        case "zentao.log": DS.brand
        case "report.weekly", "report.monthly": DS.toggle
        case "calendar": .blue
        case "feishu": .indigo
        case "ai.web": .purple
        case "scheduler": .orange
        default: DS.textSecondary
        }
    }

    // MARK: - 底部操作栏

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                runAndDismiss { app.openSettings() }
            } label: {
                Label("设置", systemImage: "gearshape")
                    .font(DS.font(12.5))
            }
            .buttonStyle(.dsGhost)

            Button {
                runAndDismiss { app.updater.checkForUpdates() }
            } label: {
                Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    .font(DS.font(12.5))
            }
            .buttonStyle(.dsGhost)
            .disabled(!app.updater.canCheckForUpdates)

            Spacer()

            Button {
                runAndDismiss { NSApp.terminate(nil) }
            } label: {
                Label("退出饭碗", systemImage: "power")
                    .font(DS.font(12.5))
            }
            .buttonStyle(.dsGhost)
        }
        .padding(.top, 8)
        .overlay(alignment: .top) { Rectangle().fill(DS.border).frame(height: 1) }
    }
}

// MARK: - 顶部工作台按钮

private struct MenuHeaderWorkspaceButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text("工作台")
                    .font(DS.font(12, .medium))
                Image(systemName: "arrow.up.right")
                    .font(DS.font(10.5, .semibold))
            }
            .foregroundStyle(DS.text)
            .padding(.horizontal, 9)
            .frame(height: DS.s(26))
            .background(hovering ? DS.hover : DS.card, in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(hovering ? DS.borderStrong : DS.border)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("打开主工作台")
    }
}

// MARK: - 今日上下班主卡

private struct MenuWorkHeroCard: View {
    let app: AppModel
    let now: Date
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let cal = app.workCalendar
        let info = cal.dayInfo(now)
        let ot = cal.overtimeHours(on: now)
        let hasSchedule = cal.hasActiveWorkSchedule(on: now)
        let end = cal.effectiveWorkEnd(on: now)
        let clockIn = cal.clockIn(on: now)
        let hasClockIn = clockIn != nil

        VStack(alignment: .leading, spacing: 0) {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: hasSchedule ? "briefcase.fill" : "cup.and.saucer.fill")
                            .font(DS.font(11.5))
                            .foregroundStyle(hasSchedule ? (ot > 0 ? .purple : DS.brand) : DS.toggle)
                        Text(info.isWorkday ? "今天上班" : (ot > 0 ? "\(info.name ?? "休息日")加班" : (info.name ?? "今天休息")))
                            .font(DS.font(12, .medium))
                            .foregroundStyle(DS.textSecondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if ot > 0 {
                            Tag("加班 +\(WorkCalendar.hoursText(ot))h", color: .purple)
                        } else if hasClockIn {
                            Tag("已打卡", color: DS.success)
                        }
                    }

                    if hasSchedule {
                        workdayHeroContent(cal: cal, end: end, ot: ot)
                        workdayTimeFooter(cal: cal, ot: ot)
                    } else {
                        offDayHeroContent(cal: cal, clockIn: clockIn)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hovering ? DS.hover.opacity(0.6) : .clear)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(hasSchedule || hasClockIn ? cal.scheduleText(on: now) : (info.name ?? "今天休息"))

            MenuOvertimeQuickBar(workCalendar: cal, date: now)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.card, in: .rect(cornerRadius: 12))
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(hovering ? DS.borderStrong : DS.border)
        }
    }

    @ViewBuilder
    private func workdayHeroContent(cal: WorkCalendar, end: Date?, ot: Double) -> some View {
        if let end, end > now {
            let progress = cal.workProgress(on: now) ?? 0
            let accent: Color = ot > 0 ? .purple : DS.brand
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("距下班 \(remainingTimeText(to: end, from: now))")
                        .font(DS.font(18.5, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(DS.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(DS.font(13, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                }
                progressBar(progress: progress, tint: accent)
            }
        } else {
            let accent: Color = ot > 0 ? .purple : DS.success
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: "moon.stars.fill")
                        .font(DS.font(15))
                        .foregroundStyle(DS.brand)
                    Text("已下班，辛苦了")
                        .font(DS.font(18.5, .semibold))
                        .foregroundStyle(DS.text)
                    Spacer(minLength: 4)
                    Text("100%")
                        .font(DS.font(12, .medium))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                }
                progressBar(progress: 1, tint: accent)
            }
        }
    }

    private func workdayTimeFooter(cal: WorkCalendar, ot: Double) -> some View {
        HStack(spacing: 6) {
            Label("上班 \(cal.onWorkTimeText(on: now))", systemImage: "sunrise")
                .font(DS.font(11.5).monospacedDigit())
                .foregroundStyle(DS.textSecondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if let endText = cal.offWorkTimeText(on: now) {
                Label("下班 \(endText)", systemImage: "sunset")
                    .font(DS.font(11.5).monospacedDigit())
                    .foregroundStyle(ot > 0 ? .purple : DS.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.top, 8)
        .overlay(alignment: .top) { Rectangle().fill(DS.border).frame(height: 1) }
    }

    @ViewBuilder
    private func offDayHeroContent(cal: WorkCalendar, clockIn: Date?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let clockIn {
                Text("已打卡 \(WorkCalendar.hmText(clockIn))")
                    .font(DS.font(18.5, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(DS.text)
                Text("在下方设置加班时长与下班提醒")
                    .font(DS.font(12))
                    .foregroundStyle(DS.textSecondary)
            } else {
                Text("好好休息")
                    .font(DS.font(18.5, .semibold))
                    .foregroundStyle(DS.text)
                if let next = cal.nextHoliday(after: now) {
                    let days = Calendar.current.dateComponents(
                        [.day],
                        from: Calendar.current.startOfDay(for: now),
                        to: next.date
                    ).day ?? 0
                    Text("距\(next.name) \(days) 天")
                        .font(DS.font(12))
                        .foregroundStyle(DS.textSecondary)
                }
            }
        }
    }

    private func progressBar(progress: Double, tint: Color) -> some View {
        let clamped = min(1, max(0, progress))
        return GeometryReader { geo in
            let width = clamped > 0 ? max(4, geo.size.width * clamped) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(DS.well)
                if width > 0 {
                    Capsule().fill(tint).frame(width: width)
                }
            }
        }
        .frame(height: 5)
    }
}

/// 今日加班时长快捷调整条：自适应工作日/休息日预设切换、±0.5h 微调、内联自定义展开与一键清除。
private struct MenuOvertimeQuickBar: View {
    let workCalendar: WorkCalendar
    let date: Date
    @State private var showCustomEditor = false

    private var presets: [Double] {
        workCalendar.isWorkday(date) ? [1, 2, 3, 4] : [2, 4, 6, 8]
    }

    var body: some View {
        let ot = workCalendar.overtimeHours(on: date)
        let isCustomActive = ot > 0 && !presets.contains(where: { abs($0 - ot) < 0.01 })

        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("加班")
                    .font(DS.font(11.5, .medium))
                    .foregroundStyle(DS.textSecondary)
                    .fixedSize()

                ForEach(presets, id: \.self) { h in
                    MenuOvertimePresetPill(
                        hours: h,
                        active: abs(ot - h) < 0.01
                    ) {
                        workCalendar.toggleOvertimeHours(h, on: date)
                    }
                }

                MenuOvertimeCustomToggleButton(
                    title: isCustomActive ? "\(WorkCalendar.hoursText(ot))h" : "自定义",
                    active: showCustomEditor || isCustomActive
                ) {
                    withAnimation(.snappy(duration: 0.18)) {
                        showCustomEditor.toggle()
                    }
                }

                Spacer(minLength: 2)

                HStack(spacing: 0) {
                    MenuOvertimeIconButton(
                        systemImage: "minus",
                        label: "减少 0.5 小时加班",
                        help: "减少 0.5 小时",
                        disabled: ot <= 0
                    ) {
                        workCalendar.adjustOvertimeHours(by: -WorkCalendar.overtimeStepHours, on: date)
                    }

                    Rectangle()
                        .fill(DS.border)
                        .frame(width: 1, height: DS.s(12))

                    MenuOvertimeIconButton(
                        systemImage: "plus",
                        label: "增加 0.5 小时加班",
                        help: "增加 0.5 小时",
                        disabled: ot >= WorkCalendar.maxOvertimeHours
                    ) {
                        workCalendar.adjustOvertimeHours(by: WorkCalendar.overtimeStepHours, on: date)
                    }
                }
                .background(DS.well, in: .rect(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(DS.border)
                }

                if ot > 0 {
                    MenuOvertimeIconButton(
                        systemImage: "xmark",
                        label: "清除今日加班",
                        help: "清除今日加班",
                        disabled: false,
                        background: DS.well,
                        border: DS.border,
                        cornerRadius: 6
                    ) {
                        workCalendar.setOvertimeHours(0, on: date)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8.5)
            .overlay(alignment: .top) { Rectangle().fill(DS.border).frame(height: 1) }

            if showCustomEditor {
                Rectangle().fill(DS.border).frame(height: 1)
                DSOvertimeEditorView(workCalendar: workCalendar, date: date, compact: true) {
                    withAnimation(.snappy(duration: 0.18)) {
                        showCustomEditor = false
                    }
                }
            }
        }
    }
}

private struct MenuOvertimeCustomToggleButton: View {
    let title: String
    let active: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(DS.font(11, active ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(active ? Color.purple : (hovering ? DS.text : DS.textSecondary))
                .padding(.horizontal, 6)
                .frame(height: DS.s(22))
                .background(
                    active ? Color.purple.opacity(0.14) : (hovering ? DS.hover : DS.well),
                    in: .capsule
                )
                .overlay {
                    Capsule().strokeBorder(
                        active ? Color.purple.opacity(0.45) : (hovering ? DS.borderStrong : DS.border)
                    )
                }
                .fixedSize()
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("展开自定义加班时长输入与打卡预览")
    }
}

private struct MenuOvertimePresetPill: View {
    let hours: Double
    let active: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let label = WorkCalendar.hoursText(hours)
        Button(action: action) {
            Text("+\(label)h")
                .font(DS.font(11, active ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(active ? Color.purple : (hovering ? DS.text : DS.textSecondary))
                .padding(.horizontal, 6.5)
                .frame(height: DS.s(22))
                .background(
                    active ? Color.purple.opacity(0.14) : (hovering ? DS.hover : DS.well),
                    in: .capsule
                )
                .overlay {
                    Capsule().strokeBorder(
                        active ? Color.purple.opacity(0.45) : (hovering ? DS.borderStrong : DS.border)
                    )
                }
                .fixedSize()
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(active ? "取消今日加班" : "设为今日加班 \(label) 小时")
    }
}

private struct MenuOvertimeIconButton: View {
    let systemImage: String
    let label: String
    let help: String
    let disabled: Bool
    var background: Color = .clear
    var border: Color? = nil
    var cornerRadius: CGFloat = 0
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(DS.font(10.5, .semibold))
                .foregroundStyle(disabled ? DS.textTertiary : (hovering ? DS.text : DS.textSecondary))
                .frame(width: DS.s(22), height: DS.s(22))
                .background(
                    hovering && !disabled ? DS.hover : background,
                    in: .rect(cornerRadius: cornerRadius)
                )
                .overlay {
                    if let border {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(hovering && !disabled ? DS.borderStrong : border)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .help(help)
    }
}

// MARK: - 今日概览状态卡片

private struct MenuStatusCard: View {
    let card: HomeCard
    let action: () -> Void
    @State private var hovering = false

    private static let cardAppearance: [String: (icon: String, tint: Color)] = [
        "zentao.today": ("square.and.pencil", DS.brand),
        "calendar.weather": ("cloud.sun.fill", .cyan),
        "scheduler.next": ("clock.badge.checkmark", .indigo),
        "report.weekly": ("doc.text", DS.toggle),
        "report.monthly": ("doc.richtext", DS.toggle),
        "feishu.card": ("book.pages", .blue),
        "aiweb.card": ("sparkles", .purple),
    ]

    var body: some View {
        let meta = Self.cardAppearance[card.id] ?? ("square.grid.2x2", DS.textSecondary)
        let value = card.value()
        let detail = card.detail()

        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: meta.icon)
                        .font(DS.font(10.5, .semibold))
                        .foregroundStyle(meta.tint)
                        .frame(width: DS.s(20), height: DS.s(20))
                        .background(meta.tint.opacity(0.14), in: .rect(cornerRadius: 6))

                    Text(card.label)
                        .font(DS.font(11.5, .medium))
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    Image(systemName: "chevron.right")
                        .font(DS.font(9.5, .semibold))
                        .foregroundStyle(DS.textTertiary)
                        .opacity(hovering ? 1 : 0)
                }

                Text(value)
                    .font(DS.font(16, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(valueColor(for: value))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(DS.font(11))
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(DS.card, in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(hovering ? DS.borderStrong : DS.border)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private func valueColor(for value: String) -> Color {
        switch value {
        case "未写", "未生成", "未设置": DS.warning
        case "已提交", "已生成": DS.success
        default: value.hasPrefix("已写") ? DS.success : DS.text
        }
    }
}

// MARK: - 快捷入口瓷砖卡

private struct ShortcutEntry: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let tint: Color
    let badge: SidebarBadge?
}

private struct MenuShortcutTile: View {
    let entry: ShortcutEntry
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 5) {
                    Image(systemName: entry.systemImage)
                        .font(DS.font(13, .medium))
                        .foregroundStyle(entry.tint)
                        .frame(width: DS.s(28), height: DS.s(28))
                        .background(entry.tint.opacity(0.13), in: .rect(cornerRadius: 8))

                    Text(entry.title)
                        .font(DS.font(11.5, .medium))
                        .foregroundStyle(DS.text)
                        .lineLimit(1)
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity)

                if let badge = entry.badge {
                    Circle()
                        .fill(badge.color)
                        .frame(width: 6, height: 6)
                        .padding(6)
                }
            }
            .background(hovering ? DS.hover : DS.card, in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(hovering ? DS.borderStrong : DS.border)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(entry.badge.map { "\(entry.title) · \($0.text)" } ?? entry.title)
    }
}
