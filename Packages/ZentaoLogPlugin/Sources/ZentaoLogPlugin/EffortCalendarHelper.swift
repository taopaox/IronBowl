import Foundation
import IronBowlKit

/// 月历视图中单个日期格的模型。
public nonisolated struct EffortCalendarCell: Sendable, Identifiable, Equatable {
    public let id: String
    public let date: Date
    public let dateString: String
    public let dayNumber: Int
    public let inMonth: Bool

    public init(date: Date, dateString: String, dayNumber: Int, inMonth: Bool) {
        self.id = dateString
        self.date = date
        self.dateString = dateString
        self.dayNumber = dayNumber
        self.inMonth = inMonth
    }
}

/// 月历视图单日工时状态（对应禅道 effort-calendar 的绿/琥珀/红/灰标识）。
public nonisolated enum EffortCalendarDayStatus: Sendable, Equatable {
    case full
    case partial
    case missing
    case rest
    case future
}

/// 单个自然月的工时统计汇总。
public nonisolated struct EffortCalendarMonthSummary: Sendable, Equatable {
    public let totalRecordedHours: Double
    public let totalPendingHours: Double
    public let totalOvertimeHours: Double
    public let loggedDayCount: Int
    public let filledWorkdayCount: Int
    public let elapsedWorkdayCount: Int
    public let totalWorkdayCount: Int
    public let missingWorkdayCount: Int
    public let entryCount: Int

    public init(
        totalRecordedHours: Double,
        totalPendingHours: Double,
        totalOvertimeHours: Double,
        loggedDayCount: Int,
        filledWorkdayCount: Int,
        elapsedWorkdayCount: Int,
        totalWorkdayCount: Int,
        missingWorkdayCount: Int,
        entryCount: Int
    ) {
        self.totalRecordedHours = totalRecordedHours
        self.totalPendingHours = totalPendingHours
        self.totalOvertimeHours = totalOvertimeHours
        self.loggedDayCount = loggedDayCount
        self.filledWorkdayCount = filledWorkdayCount
        self.elapsedWorkdayCount = elapsedWorkdayCount
        self.totalWorkdayCount = totalWorkdayCount
        self.missingWorkdayCount = missingWorkdayCount
        self.entryCount = entryCount
    }
}

/// 月历网格生成、单日状态判定与月度统计辅助逻辑。
public nonisolated enum EffortCalendarLayout {
    public static var gregorianMondayCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        cal.firstWeekday = 2
        return cal
    }

    public static let weekdayTitles = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    public static func monthStart(for date: Date, calendar: Calendar = gregorianMondayCalendar) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: 1))
            ?? calendar.startOfDay(for: date)
    }

    public static func shiftMonth(_ date: Date, by delta: Int, calendar: Calendar = gregorianMondayCalendar) -> Date {
        let base = monthStart(for: date, calendar: calendar)
        let shifted = calendar.date(byAdding: .month, value: delta, to: base) ?? base
        return monthStart(for: shifted, calendar: calendar)
    }

    public static func monthKey(for date: Date, calendar: Calendar = gregorianMondayCalendar) -> String {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", comps.year ?? 1970, comps.month ?? 1)
    }

    public static func monthTitle(for date: Date, calendar: Calendar = gregorianMondayCalendar) -> String {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return "\(comps.year ?? 1970)年\(comps.month ?? 1)月"
    }

    /// 生成从本月 1 日所在周的周一开始、到月末所在周的周日结束的完整 7 列网格。
    public static func gridCells(for monthDate: Date, calendar: Calendar = gregorianMondayCalendar) -> [EffortCalendarCell] {
        let firstOfMonth = monthStart(for: monthDate, calendar: calendar)
        let targetComps = calendar.dateComponents([.year, .month], from: firstOfMonth)
        let dayCount = calendar.range(of: .day, in: .month, for: firstOfMonth)?.count ?? 30
        let lastOfMonth = calendar.date(byAdding: .day, value: dayCount - 1, to: firstOfMonth) ?? firstOfMonth

        let firstWeekday = calendar.component(.weekday, from: firstOfMonth) // 1 = 周日 ... 7 = 周六
        let leadingDays = (firstWeekday + 5) % 7
        let lastWeekday = calendar.component(.weekday, from: lastOfMonth)
        let trailingDays = (8 - lastWeekday) % 7

        guard let gridStart = calendar.date(byAdding: .day, value: -leadingDays, to: firstOfMonth) else {
            return []
        }
        let totalCount = leadingDays + dayCount + trailingDays
        return (0..<totalCount).compactMap { offset in
            guard let cellDate = calendar.date(byAdding: .day, value: offset, to: gridStart) else { return nil }
            let start = calendar.startOfDay(for: cellDate)
            let comps = calendar.dateComponents([.year, .month, .day], from: start)
            let inMonth = comps.year == targetComps.year && comps.month == targetComps.month
            return EffortCalendarCell(
                date: start,
                dateString: WorkCalendar.dayString(start),
                dayNumber: comps.day ?? 1,
                inMonth: inMonth
            )
        }
    }

    public static func dayStatus(
        date: Date,
        today: Date = Date(),
        isWorkday: Bool,
        targetHours: Double,
        recordedHours: Double,
        pendingHours: Double,
        calendar: Calendar = gregorianMondayCalendar
    ) -> EffortCalendarDayStatus {
        let dayStart = calendar.startOfDay(for: date)
        let todayStart = calendar.startOfDay(for: today)
        let isFuture = dayStart > todayStart
        let hasPending = pendingHours > 0.001
        let hasRecorded = recordedHours > 0.001

        if hasPending {
            return .partial
        }
        if hasRecorded {
            if targetHours > 0.001 {
                return recordedHours + 0.001 >= targetHours ? .full : .partial
            }
            return .full
        }
        if isFuture {
            return .future
        }
        if isWorkday && targetHours > 0.001 {
            return .missing
        }
        return .rest
    }

    public static func summarizeMonth(
        cells: [EffortCalendarCell],
        today: Date = Date(),
        recordedByDate: [String: [DraftEntry]],
        pendingByDate: [String: [DraftEntry]],
        isWorkday: (Date) -> Bool,
        targetHours: (Date) -> Double,
        calendar: Calendar = gregorianMondayCalendar
    ) -> EffortCalendarMonthSummary {
        let todayStart = calendar.startOfDay(for: today)
        var totalRecorded = 0.0
        var totalPending = 0.0
        var totalOvertime = 0.0
        var loggedDays = 0
        var filledWorkdays = 0
        var elapsedWorkdays = 0
        var totalWorkdays = 0
        var missingWorkdays = 0
        var entryCount = 0

        for cell in cells where cell.inMonth {
            let recorded = recordedByDate[cell.dateString] ?? []
            let pending = (pendingByDate[cell.dateString] ?? []).filter { !$0.isRecorded }
            let recHours = recorded.reduce(0) { $0 + $1.hours }
            let penHours = pending.reduce(0) { $0 + $1.hours }
            let otHours = recorded.filter(\.isOvertime).reduce(0) { $0 + $1.hours }
                + pending.filter(\.isOvertime).reduce(0) { $0 + $1.hours }

            totalRecorded += recHours
            totalPending += penHours
            totalOvertime += otHours
            entryCount += recorded.count
            if recHours > 0.001 {
                loggedDays += 1
            }

            let workday = isWorkday(cell.date)
            let target = targetHours(cell.date)
            if workday {
                totalWorkdays += 1
                if cell.date <= todayStart {
                    elapsedWorkdays += 1
                }
                let status = dayStatus(
                    date: cell.date,
                    today: todayStart,
                    isWorkday: workday,
                    targetHours: target,
                    recordedHours: recHours,
                    pendingHours: penHours,
                    calendar: calendar
                )
                switch status {
                case .full:
                    filledWorkdays += 1
                case .missing:
                    missingWorkdays += 1
                case .partial, .rest, .future:
                    break
                }
            }
        }

        return EffortCalendarMonthSummary(
            totalRecordedHours: totalRecorded,
            totalPendingHours: totalPending,
            totalOvertimeHours: totalOvertime,
            loggedDayCount: loggedDays,
            filledWorkdayCount: filledWorkdays,
            elapsedWorkdayCount: elapsedWorkdays,
            totalWorkdayCount: totalWorkdays,
            missingWorkdayCount: missingWorkdays,
            entryCount: entryCount
        )
    }

    /// 将多行日志文本折叠为日历格子内单行显示的紧凑摘要。
    public static func compactWorkSnippet(_ work: String) -> String {
        work.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
