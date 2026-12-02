import IronBowlKit
import SwiftUI

struct EffortCalendarView: View {
    @Bindable var model: LogModel

    private var palette: JournalPalette {
        JournalPalette(preset: model.settings[JournalKeys.paperPreset])
    }

    private var monthKey: String {
        EffortCalendarLayout.monthKey(for: model.calendarMonth)
    }

    private var cells: [EffortCalendarCell] {
        EffortCalendarLayout.gridCells(for: model.calendarMonth)
    }

    private var weekRows: [[EffortCalendarCell]] {
        stride(from: 0, to: cells.count, by: 7).map { start in
            Array(cells[start..<min(start + 7, cells.count)])
        }
    }

    private var summary: EffortCalendarMonthSummary {
        EffortCalendarLayout.summarizeMonth(
            cells: cells,
            recordedByDate: model.recordedByDate,
            pendingByDate: model.pendingByDate,
            isWorkday: { model.context.workCalendar.isWorkday($0) },
            targetHours: { model.targetHours(on: $0) }
        )
    }

    var body: some View {
        let p = palette
        let cal = EffortCalendarLayout.gregorianMondayCalendar
        let selectedStart = cal.startOfDay(for: model.selectedCalendarDate)

        VStack(alignment: .leading, spacing: 14) {
            monthToolbar(palette: p, summary: summary)

            if let err = model.monthErrorMessage {
                DSBanner(.danger, "同步禅道月度工时失败：\(err)", actionTitle: "重试") {
                    Task { await model.loadMonthRecorded(for: model.calendarMonth, force: true) }
                }
            }

            GeometryReader { geo in
                if geo.size.width >= 1020 {
                    HStack(alignment: .top, spacing: 16) {
                        ScrollView {
                            calendarGrid(palette: p, selectedStart: selectedStart)
                                .padding(.bottom, 6)
                        }
                        .scrollIndicators(.never)

                        EffortCalendarDayInspector(
                            model: model,
                            date: selectedStart,
                            palette: p
                        )
                        .frame(width: 310)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            calendarGrid(palette: p, selectedStart: selectedStart)
                            EffortCalendarDayInspector(
                                model: model,
                                date: selectedStart,
                                palette: p
                            )
                        }
                        .padding(.bottom, 6)
                    }
                    .scrollIndicators(.never)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .task(id: monthKey) {
            await model.loadMonthRecorded(for: model.calendarMonth)
        }
    }

    // MARK: - 顶部月份控制与月度统计栏

    @ViewBuilder
    private func monthToolbar(palette p: JournalPalette, summary: EffortCalendarMonthSummary) -> some View {
        let cal = EffortCalendarLayout.gregorianMondayCalendar
        let comps = cal.dateComponents([.year, .month], from: model.calendarMonth)
        let currentYear = comps.year ?? cal.component(.year, from: Date())
        let currentMonth = comps.month ?? 1
        let nowYear = cal.component(.year, from: Date())
        let yearRange = (nowYear - 5)...(nowYear + 1)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Button {
                        Task { await model.shiftCalendarMonth(by: -1) }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.journalSecondary(p))
                    .help("上一月")

                    DSPicker(
                        selection: Binding(
                            get: { currentYear },
                            set: { newYear in
                                selectMonth(year: newYear, month: currentMonth, cal: cal)
                            }
                        ),
                        options: yearRange.map { DSPickerOption($0, title: "\($0)年") },
                        width: 84
                    )

                    DSPicker(
                        selection: Binding(
                            get: { currentMonth },
                            set: { newMonth in
                                selectMonth(year: currentYear, month: newMonth, cal: cal)
                            }
                        ),
                        options: (1...12).map { DSPickerOption($0, title: "\($0)月") },
                        width: 72
                    )

                    Button {
                        Task { await model.shiftCalendarMonth(by: 1) }
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.journalSecondary(p))
                    .help("下一月")

                    Button("本月") {
                        Task { await model.goCalendarToday() }
                    }
                    .buttonStyle(.journalSecondary(p))
                }

                if model.isLoadingMonth {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text("同步禅道工时…")
                            .font(DS.font(11.5))
                            .foregroundStyle(p.inkSecondary)
                    }
                    .padding(.leading, 4)
                }

                Spacer(minLength: 8)

                // 图例（对齐禅道 effort-calendar）
                HStack(spacing: 10) {
                    legendDot("已达标", color: p.stampGreen, palette: p)
                    legendDot("未满/草稿", color: p.stampAmber, palette: p)
                    legendDot("漏填", color: p.stampRed, palette: p)
                    legendDot("加班", color: p.stampPurple, palette: p)
                    legendDot("休息", color: p.inkTertiary, palette: p)
                }
            }

            HStack(spacing: 8) {
                statPill(
                    title: "本月已记",
                    value: "\(hoursText(summary.totalRecordedHours))h",
                    detail: "\(summary.entryCount) 条",
                    color: p.stampGreen,
                    palette: p
                )

                if summary.totalOvertimeHours > 0.001 {
                    statPill(
                        title: "加班",
                        value: "\(hoursText(summary.totalOvertimeHours))h",
                        detail: nil,
                        color: p.stampPurple,
                        palette: p
                    )
                }

                if summary.totalPendingHours > 0.001 {
                    statPill(
                        title: "草稿",
                        value: "\(hoursText(summary.totalPendingHours))h",
                        detail: "待提交",
                        color: p.stampAmber,
                        palette: p
                    )
                }

                statPill(
                    title: "已填满工作日",
                    value: "\(summary.filledWorkdayCount)/\(summary.elapsedWorkdayCount)",
                    detail: "共 \(summary.totalWorkdayCount) 工作日",
                    color: p.stampBlue,
                    palette: p
                )

                if summary.missingWorkdayCount > 0 {
                    statPill(
                        title: "漏填",
                        value: "\(summary.missingWorkdayCount) 天",
                        detail: "待补录",
                        color: p.stampRed,
                        palette: p
                    )
                }

                Spacer()

                Text("单击查看详情 · 双击进入当天手账补写")
                    .font(DS.font(11))
                    .foregroundStyle(p.inkTertiary)
            }
        }
    }

    private func selectMonth(year: Int, month: Int, cal: Calendar) {
        guard let next = cal.date(from: DateComponents(year: year, month: month, day: 1)) else { return }
        model.calendarMonth = EffortCalendarLayout.monthStart(for: next, calendar: cal)
        let today = cal.startOfDay(for: Date())
        if EffortCalendarLayout.monthKey(for: model.calendarMonth) == EffortCalendarLayout.monthKey(for: today) {
            model.selectedCalendarDate = today
        } else {
            model.selectedCalendarDate = model.calendarMonth
        }
    }

    private func legendDot(_ title: String, color: Color, palette p: JournalPalette) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(title)
                .font(DS.font(11))
                .foregroundStyle(p.inkSecondary)
        }
    }

    private func statPill(
        title: String,
        value: String,
        detail: String?,
        color: Color,
        palette p: JournalPalette
    ) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(DS.font(11, .medium))
                .foregroundStyle(p.inkSecondary)
            Text(value)
                .font(DS.font(12, .bold).monospacedDigit())
                .foregroundStyle(color)
            if let detail {
                Text(detail)
                    .font(DS.font(10.5))
                    .foregroundStyle(p.inkTertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(p.paperCard, in: .capsule)
        .overlay {
            Capsule().strokeBorder(color.opacity(0.28))
        }
    }

    // MARK: - 7 列月历网格

    private func calendarGrid(palette p: JournalPalette, selectedStart: Date) -> some View {
        let cal = EffortCalendarLayout.gregorianMondayCalendar
        let todayStart = cal.startOfDay(for: Date())

        return VStack(spacing: 0) {
            // 星期表头（周一 ~ 周日）
            HStack(spacing: 0) {
                ForEach(Array(EffortCalendarLayout.weekdayTitles.enumerated()), id: \.offset) { idx, title in
                    let isWeekend = idx >= 5
                    Text(title)
                        .font(DS.font(12, .bold))
                        .foregroundStyle(isWeekend ? p.stampRed.opacity(0.85) : p.inkSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(p.paperAlt)
                        .overlay(alignment: .trailing) {
                            if idx < 6 {
                                Rectangle().fill(p.border).frame(width: 1)
                            }
                        }
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(p.borderStrong).frame(height: 1)
            }

            // 周行网格
            ForEach(Array(weekRows.enumerated()), id: \.offset) { rowIdx, row in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { colIdx, cell in
                        let isSelected = cell.date == selectedStart
                        let isToday = cell.date == todayStart
                        EffortCalendarDayCell(
                            model: model,
                            cell: cell,
                            isSelected: isSelected,
                            isToday: isToday,
                            palette: p,
                            onSelect: {
                                model.selectedCalendarDate = cell.date
                            },
                            onOpenDaily: {
                                Task { await model.jumpToDaily(date: cell.date) }
                            }
                        )
                        .overlay(alignment: .trailing) {
                            if colIdx < 6 {
                                Rectangle().fill(p.border).frame(width: 1)
                            }
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if rowIdx < weekRows.count - 1 {
                        Rectangle().fill(p.border).frame(height: 1)
                    }
                }
            }
        }
        .background(p.paperCard)
        .clipShape(.rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(p.borderStrong)
        }
    }
}

// MARK: - 单个日期格子

private struct EffortCalendarDayCell: View {
    let model: LogModel
    let cell: EffortCalendarCell
    let isSelected: Bool
    let isToday: Bool
    let palette: JournalPalette
    let onSelect: () -> Void
    let onOpenDaily: () -> Void

    @State private var isHovering = false

    private var recorded: [DraftEntry] {
        model.recordedEntries(forDateString: cell.dateString)
    }

    private var pending: [DraftEntry] {
        model.pendingEntries(forDateString: cell.dateString).filter { !$0.isRecorded }
    }

    private var allEntries: [DraftEntry] {
        recorded + pending
    }

    private var recordedHours: Double {
        recorded.reduce(0) { $0 + $1.hours }
    }

    private var pendingHours: Double {
        pending.reduce(0) { $0 + $1.hours }
    }

    private var dayInfo: DayInfo {
        model.context.workCalendar.dayInfo(cell.date)
    }

    private var status: EffortCalendarDayStatus {
        EffortCalendarLayout.dayStatus(
            date: cell.date,
            isWorkday: dayInfo.isWorkday,
            targetHours: model.targetHours(on: cell.date),
            recordedHours: recordedHours,
            pendingHours: pendingHours
        )
    }

    private var cellBackground: Color {
        if isSelected {
            return palette.stampBlue.opacity(0.08)
        }
        if !cell.inMonth {
            return palette.paperAlt.opacity(0.55)
        }
        switch status {
        case .full:
            return palette.stampGreen.opacity(0.045)
        case .partial:
            return palette.stampAmber.opacity(0.055)
        case .missing:
            return palette.stampRed.opacity(0.045)
        case .rest:
            return palette.paperAlt.opacity(0.45)
        case .future:
            return palette.paperCard
        }
    }

    private var statusColor: Color {
        switch status {
        case .full: palette.stampGreen
        case .partial: palette.stampAmber
        case .missing: palette.stampRed
        case .rest, .future: palette.inkTertiary
        }
    }

    var body: some View {
        let p = palette
        let totalHours = recordedHours + pendingHours
        let visibleEntries = Array(allEntries.prefix(3))
        let overflowCount = max(0, allEntries.count - visibleEntries.count)

        VStack(alignment: .leading, spacing: 5) {
            // 格头：日期号 + 休/班标签 + 工时徽章 + 悬浮写日志按钮
            HStack(spacing: 4) {
                if isToday {
                    Text("\(cell.dayNumber)")
                        .font(DS.font(11.5, .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(p.stampRed, in: .circle)
                } else {
                    Text("\(cell.dayNumber)")
                        .font(DS.font(12.5, .bold).monospacedDigit())
                        .foregroundStyle(dayInfo.isWorkday ? p.ink : p.stampRed.opacity(0.82))
                }

                if dayInfo.kind == .holiday {
                    Text(dayInfo.name ?? "休")
                        .font(DS.font(9.5, .semibold))
                        .foregroundStyle(p.stampRed)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(p.stampRed.opacity(0.10), in: .rect(cornerRadius: 4))
                } else if dayInfo.kind == .makeupWorkday {
                    Text("班")
                        .font(DS.font(9.5, .semibold))
                        .foregroundStyle(p.inkSecondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(p.border, in: .rect(cornerRadius: 4))
                } else if !dayInfo.isWorkday {
                    Text("休")
                        .font(DS.font(9.5))
                        .foregroundStyle(p.inkTertiary)
                }

                Spacer(minLength: 2)

                if isHovering {
                    Button {
                        onOpenDaily()
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(DS.font(10.5, .semibold))
                            .foregroundStyle(p.stampRed)
                            .padding(3)
                            .background(p.paperCard, in: .rect(cornerRadius: 4))
                            .overlay {
                                RoundedRectangle(cornerRadius: 4).strokeBorder(p.borderStrong)
                            }
                    }
                    .buttonStyle(.plain)
                    .help("打开这天的手账写/补录日报")
                }

                if totalHours > 0.001 {
                    Text("\(hoursText(totalHours))h")
                        .font(DS.font(10.5, .bold).monospacedDigit())
                        .foregroundStyle(statusColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(statusColor.opacity(0.12), in: .capsule)
                } else if status == .missing {
                    Text("未填")
                        .font(DS.font(10, .semibold))
                        .foregroundStyle(p.stampRed)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(p.stampRed.opacity(0.12), in: .capsule)
                }
            }

            // 格内日报条（仿禅道 effort-calendar.html）
            if allEntries.isEmpty {
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(visibleEntries) { entry in
                        EffortCalendarCellRow(
                            entry: entry,
                            title: model.entryTitle(entry),
                            palette: p
                        )
                    }
                    if overflowCount > 0 {
                        Text("+ 还有 \(overflowCount) 条")
                            .font(DS.font(10, .medium))
                            .foregroundStyle(p.inkSecondary)
                            .padding(.leading, 3)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .background(cellBackground)
        .opacity(cell.inMonth ? 1.0 : 0.45)
        .overlay {
            if isSelected {
                Rectangle()
                    .strokeBorder(p.stampBlue, lineWidth: 2)
            } else if isToday {
                Rectangle()
                    .strokeBorder(p.stampRed.opacity(0.55), lineWidth: 1.5)
            }
        }
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) {
            onSelect()
            onOpenDaily()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
    }
}

private struct EffortCalendarCellRow: View {
    let entry: DraftEntry
    let title: String
    let palette: JournalPalette

    private var accent: Color {
        if !entry.isRecorded {
            return palette.stampAmber
        }
        if entry.isOvertime {
            return palette.stampPurple
        }
        return palette.stampGreen
    }

    private var summaryText: String {
        let compact = EffortCalendarLayout.compactWorkSnippet(entry.work)
        return compact.isEmpty ? title : compact
    }

    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1)
                .fill(accent)
                .frame(width: 2.5, height: 12)

            Text("\(hoursText(entry.hours))h")
                .font(DS.font(10, .bold).monospacedDigit())
                .foregroundStyle(accent)

            Text(summaryText)
                .font(DS.font(10.5))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.09), in: .rect(cornerRadius: 4))
        .help("\(title) · \(hoursText(entry.hours))h\(entry.isRecorded ? "" : "（草稿）")\n\(entry.work)")
    }
}

// MARK: - 右侧单日日报明细面板

private struct EffortCalendarDayInspector: View {
    let model: LogModel
    let date: Date
    let palette: JournalPalette

    private var dateString: String {
        WorkCalendar.dayString(date)
    }

    private var recorded: [DraftEntry] {
        model.recordedEntries(forDateString: dateString)
    }

    private var pending: [DraftEntry] {
        model.pendingEntries(forDateString: dateString).filter { !$0.isRecorded }
    }

    private var dayInfo: DayInfo {
        model.context.workCalendar.dayInfo(date)
    }

    var body: some View {
        let p = palette
        let recHours = recorded.reduce(0) { $0 + $1.hours }
        let penNormal = pending.filter { !$0.isOvertime }.reduce(0) { $0 + $1.hours }
        let penOT = pending.filter(\.isOvertime).reduce(0) { $0 + $1.hours }
        let target = model.targetHours(on: date)
        let isToday = Calendar.current.isDateInToday(date)
        let plannedOT = model.overtimeHours(on: date)
        let dayLabel = dayInfo.isWorkday
            ? "工作日"
            : (plannedOT > 0 ? "\(dayInfo.name ?? "休息日")加班" : (dayInfo.name ?? "休息日"))

        JournalPaperCard(palette: p, padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                // 头部日期信息
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("\(CN.monthDay(date)) · \(CN.weekdayShort(date))")
                                .font(JournalPalette.serif(18, .bold))
                                .foregroundStyle(p.ink)
                            if isToday {
                                Tag("今天", color: p.stampRed)
                            }
                        }
                        Text("\(Calendar.current.component(.year, from: date))年 · \(dayLabel)")
                            .font(DS.font(11.5))
                            .foregroundStyle(p.inkSecondary)
                    }
                    Spacer(minLength: 4)
                    if recHours > 0.001 {
                        Tag("\(hoursText(recHours))h", color: recHours + 0.001 >= target ? p.stampGreen : p.stampAmber)
                    }
                }

                // 工时进度条
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("已入账 \(hoursText(recHours))h")
                            .foregroundStyle(p.stampGreen)
                        if penNormal + penOT > 0.001 {
                            Text("+ 草稿 \(hoursText(penNormal + penOT))h")
                                .foregroundStyle(p.stampAmber)
                        }
                        Spacer()
                        Text("目标 \(hoursText(target))h")
                            .foregroundStyle(p.inkSecondary)
                    }
                    .font(DS.font(11.5, .semibold).monospacedDigit())

                    JournalProgressBar(
                        recorded: recHours,
                        draftNormal: penNormal,
                        draftOvertime: penOT,
                        target: target,
                        palette: p
                    )
                }

                Button {
                    Task { await model.jumpToDaily(date: date) }
                } label: {
                    Label(
                        pending.isEmpty && recHours >= max(target, 0.1) ? "打开当天手账" : "去这天写/补录日报",
                        systemImage: "square.and.pencil"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.journalPrimary(tint: p.stampRed))

                Divider().overlay(p.border)

                // 条目明细列表
                if recorded.isEmpty && pending.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(dayInfo.isWorkday ? "当天暂无禅道工时记录" : "当天为休息日，暂无工时记录")
                            .font(DS.font(13, .semibold))
                            .foregroundStyle(p.inkSecondary)
                        Text("点击上方按钮即可切换到这一天的活页手账，扫描 Git 提交并生成或手写日报。")
                            .font(DS.font(11.5))
                            .foregroundStyle(p.inkTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 8)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if !pending.isEmpty {
                                Text("待提交草稿（\(pending.count)）")
                                    .font(DS.font(11.5, .bold))
                                    .foregroundStyle(p.stampAmber)
                                ForEach(pending) { entry in
                                    EffortCalendarInspectorEntryCard(
                                        model: model,
                                        dateString: dateString,
                                        entry: entry,
                                        isDraft: true,
                                        palette: p
                                    )
                                }
                            }
                            if !recorded.isEmpty {
                                Text("已入账禅道（\(recorded.count)）")
                                    .font(DS.font(11.5, .bold))
                                    .foregroundStyle(p.stampGreen)
                                ForEach(recorded) { entry in
                                    EffortCalendarInspectorEntryCard(
                                        model: model,
                                        dateString: dateString,
                                        entry: entry,
                                        isDraft: false,
                                        palette: p
                                    )
                                }
                            }
                        }
                        .padding(.bottom, 4)
                    }
                    .scrollIndicators(.never)
                }
            }
        }
    }
}

private struct EffortCalendarInspectorEntryCard: View {
    let model: LogModel
    let dateString: String
    let entry: DraftEntry
    let isDraft: Bool
    let palette: JournalPalette

    @State private var isEditing = false
    @State private var editTaskID: Int?
    @State private var editWork = ""
    @State private var editHours = 1.0
    @State private var editLeft = 0.0
    @State private var editOvertime = false
    @State private var localError: String?
    @State private var confirmDelete = false

    private var isSaving: Bool {
        model.updatingRecordedIDs.contains(entry.id)
    }

    var body: some View {
        let p = palette
        let accent = isEditing ? p.stampAmber : (isDraft ? p.stampAmber : (entry.isOvertime ? p.stampPurple : p.stampGreen))
        let title = model.entryProjectAndTitle(entry)
        let trimmed = entry.work.trimmingCharacters(in: .whitespacesAndNewlines)
        let isHighlighted = JournalHighlight.isHighlighted(date: dateString, work: entry.work, in: model.settings)
        let isTaskChanged = editTaskID != entry.taskID
        let missingTargetTask = isTaskChanged && editTaskID == nil

        VStack(alignment: .leading, spacing: 6) {
            if isEditing {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        Tag("修改已入账", color: p.stampAmber)
                        Spacer(minLength: 2)
                        if isSaving {
                            ProgressView().controlSize(.mini)
                        }
                    }

                    DSPicker(
                        selection: $editTaskID,
                        options: model.recordedTaskPickerOptions(for: entry),
                        width: 244,
                        menuWidth: 320
                    )
                    .disabled(isSaving)

                    if isTaskChanged {
                        Text("将迁至新任务并删除原记录")
                            .font(DS.font(11))
                            .foregroundStyle(p.stampAmber)
                    }

                    TextEditor(text: $editWork)
                        .font(DS.font(12.5))
                        .lineSpacing(3)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 62)
                        .padding(7)
                        .background(p.paperCard, in: .rect(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(p.borderStrong) }
                        .disabled(isSaving)

                    HStack(spacing: 6) {
                        Text("消耗")
                            .font(DS.font(11))
                            .foregroundStyle(p.inkSecondary)
                        DSStepper(value: $editHours, in: 0.5...24, step: 0.5) { "\(hoursText($0))h" }
                            .disabled(isSaving)

                        Spacer(minLength: 2)

                        Text("剩")
                            .font(DS.font(11))
                            .foregroundStyle(p.inkSecondary)
                        TextField("", value: $editLeft, format: .number)
                            .textFieldStyle(.ds)
                            .frame(width: 48)
                            .disabled(isSaving)
                    }

                    HStack(spacing: 6) {
                        Toggle("加班", isOn: $editOvertime)
                            .toggleStyle(.checkbox)
                            .font(DS.font(11))
                            .foregroundStyle(p.inkSecondary)
                            .disabled(isSaving)

                        Spacer(minLength: 4)

                        Button("取消") {
                            localError = nil
                            isEditing = false
                        }
                        .buttonStyle(.journalSecondary(p))
                        .disabled(isSaving)

                        Button("保存") {
                            localError = nil
                            Task {
                                if let err = await model.updateRecordedEntry(
                                    entry,
                                    forDateString: dateString,
                                    taskID: editTaskID,
                                    hours: editHours,
                                    left: editLeft,
                                    work: editWork,
                                    isOvertime: editOvertime
                                ) {
                                    localError = err
                                } else {
                                    isEditing = false
                                }
                            }
                        }
                        .buttonStyle(.journalPrimary(tint: p.stampGreen))
                        .disabled(isSaving || missingTargetTask || editWork.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editHours <= 0)
                    }

                    if let localError {
                        Text(localError)
                            .font(DS.font(11))
                            .foregroundStyle(p.stampRed)
                    }
                }
                .onChange(of: editTaskID) { _, nextID in
                    editLeft = model.suggestedLeft(forNewTaskID: nextID, original: entry, hours: editHours)
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Text(trimmed.isEmpty ? "（无工作内容说明）" : trimmed)
                        .font(DS.font(12.5, .medium))
                        .foregroundStyle(trimmed.isEmpty ? p.inkTertiary : p.ink)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(.horizontal, isHighlighted ? 4 : 0)
                        .background(isHighlighted ? p.highlightFill : .clear, in: .rect(cornerRadius: 4))

                    Spacer(minLength: 4)

                    Text("\(hoursText(entry.hours))h")
                        .font(DS.font(12.5, .bold).monospacedDigit())
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.12), in: .rect(cornerRadius: 5))
                }

                HStack(spacing: 5) {
                    Tag(isDraft ? "草稿" : "已入账", color: accent)
                    if entry.isOvertime {
                        Tag("加班", color: p.stampPurple)
                    }
                    Text(title)
                        .font(DS.font(11))
                        .foregroundStyle(p.inkSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Button {
                        JournalHighlight.toggle(date: dateString, work: entry.work, in: model.settings)
                    } label: {
                        Image(systemName: "highlighter")
                            .font(DS.font(11))
                            .foregroundStyle(isHighlighted ? p.stampAmber : p.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .disabled(trimmed.isEmpty || isSaving)
                    .help(isHighlighted ? "取消荧光笔重点" : "标为荧光笔重点")

                    if !isDraft {
                        Button {
                            editTaskID = entry.taskID
                            editWork = entry.work
                            editHours = max(0.5, entry.hours)
                            editLeft = max(0, entry.left)
                            editOvertime = entry.isOvertime
                            localError = nil
                            isEditing = true
                            if model.isConfigured && model.openTasks.isEmpty && !model.isLoadingTasks {
                                Task { await model.loadTasks() }
                            }
                        } label: {
                            Image(systemName: "pencil")
                                .font(DS.font(11))
                                .foregroundStyle(p.inkSecondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                        .help("修改已入账的项目/任务、内容与工时并同步禅道")

                        Button {
                            confirmDelete = true
                        } label: {
                            Image(systemName: "trash")
                                .font(DS.font(11))
                                .foregroundStyle(p.stampRed.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                        .help("删除已入账日报")
                    }
                }

                if let localError {
                    Text(localError)
                        .font(DS.font(11))
                        .foregroundStyle(p.stampRed)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((!isEditing && isHighlighted) ? p.stickyFill : p.paperAlt, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder((!isEditing && isHighlighted) ? p.stickyBorder : p.border)
        }
        .alert("删除这条已入账日报？", isPresented: $confirmDelete) {
            Button("确认删除", role: .destructive) {
                Task {
                    if let err = await model.deleteRecordedEntry(entry, forDateString: dateString) {
                        localError = err
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.isConfigured
                 ? "将从禅道和本机记录中永久删除「\(title)」的 \(hoursText(entry.hours))h 日志。"
                 : "将从本机记录中删除「\(title)」的 \(hoursText(entry.hours))h 日志。")
        }
    }
}
