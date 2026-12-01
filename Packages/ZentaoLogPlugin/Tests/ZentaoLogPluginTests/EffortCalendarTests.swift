import Foundation
import IronBowlKit
import Testing
@testable import ZentaoLogPlugin

private func makeDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var cal = EffortCalendarLayout.gregorianMondayCalendar
    cal.timeZone = .current
    return cal.date(from: DateComponents(year: year, month: month, day: day))!
}

@Test func effortCalendarGridAlignsMondayToSunday() {
    // 2026-12-01 是周二，12-31 是周四 -> 应从 2026-11-30(周一) 到 2027-01-03(周日)，共 35 格（5 行）
    let dec2026 = makeDate(2026, 12, 15)
    let decCells = EffortCalendarLayout.gridCells(for: dec2026)
    #expect(decCells.count == 35)
    #expect(decCells.first?.dateString == "2026-11-30")
    #expect(decCells.first?.inMonth == false)
    #expect(decCells[1].dateString == "2026-12-01")
    #expect(decCells[1].inMonth == true)
    #expect(decCells.last?.dateString == "2027-01-03")
    #expect(decCells.last?.inMonth == false)
    #expect(decCells.filter(\.inMonth).count == 31)

    // 2026-08-01 是周六，08-31 是周一 -> 应跨 6 周（42 格），从 2026-07-27 到 2026-09-06
    let aug2026 = makeDate(2026, 8, 1)
    let augCells = EffortCalendarLayout.gridCells(for: aug2026)
    #expect(augCells.count == 42)
    #expect(augCells.first?.dateString == "2026-07-27")
    #expect(augCells.last?.dateString == "2026-09-06")
    #expect(augCells.filter(\.inMonth).count == 31)
}

@Test func effortCalendarDayStatusCoversAllStates() {
    let cal = EffortCalendarLayout.gregorianMondayCalendar
    let today = makeDate(2026, 12, 10)

    // 工作日达标
    #expect(EffortCalendarLayout.dayStatus(
        date: makeDate(2026, 12, 8),
        today: today,
        isWorkday: true,
        targetHours: 8,
        recordedHours: 8,
        pendingHours: 0,
        calendar: cal
    ) == .full)

    // 工作日部分填报
    #expect(EffortCalendarLayout.dayStatus(
        date: makeDate(2026, 12, 8),
        today: today,
        isWorkday: true,
        targetHours: 8,
        recordedHours: 5,
        pendingHours: 0,
        calendar: cal
    ) == .partial)

    // 有草稿即使已录满 8h 也显示 partial（提示待提交）
    #expect(EffortCalendarLayout.dayStatus(
        date: makeDate(2026, 12, 8),
        today: today,
        isWorkday: true,
        targetHours: 8,
        recordedHours: 8,
        pendingHours: 2,
        calendar: cal
    ) == .partial)

    // 今天或过去工作日无工时 -> missing
    #expect(EffortCalendarLayout.dayStatus(
        date: today,
        today: today,
        isWorkday: true,
        targetHours: 8,
        recordedHours: 0,
        pendingHours: 0,
        calendar: cal
    ) == .missing)

    // 休息日无工时 -> rest
    #expect(EffortCalendarLayout.dayStatus(
        date: makeDate(2026, 12, 6),
        today: today,
        isWorkday: false,
        targetHours: 0,
        recordedHours: 0,
        pendingHours: 0,
        calendar: cal
    ) == .rest)

    // 休息日加班已填 -> full
    #expect(EffortCalendarLayout.dayStatus(
        date: makeDate(2026, 12, 6),
        today: today,
        isWorkday: false,
        targetHours: 4,
        recordedHours: 4,
        pendingHours: 0,
        calendar: cal
    ) == .full)

    // 未来工作日无工时 -> future
    #expect(EffortCalendarLayout.dayStatus(
        date: makeDate(2026, 12, 12),
        today: today,
        isWorkday: true,
        targetHours: 8,
        recordedHours: 0,
        pendingHours: 0,
        calendar: cal
    ) == .future)
}

@Test func effortCalendarMonthSummaryIgnoresOutOfMonthPaddingCells() {
    let cal = EffortCalendarLayout.gregorianMondayCalendar
    let dec2026 = makeDate(2026, 12, 1)
    let cells = EffortCalendarLayout.gridCells(for: dec2026, calendar: cal)
    let today = makeDate(2026, 12, 3) // 12 月前 3 天均为工作日（周二、周三、周四）

    let recordedByDate: [String: [DraftEntry]] = [
        // 11-30 属于跨月前导格，不应该被计入 12 月汇总
        "2026-11-30": [DraftEntry(taskID: 1, hours: 8, left: 0, work: "上月工作日", isRecorded: true)],
        // 12-01 正常 8h + 加班 2h
        "2026-12-01": [
            DraftEntry(taskID: 1, hours: 8, left: 0, work: "功能开发", isRecorded: true),
            DraftEntry(taskID: 1, hours: 2, left: 0, work: "晚上联调", isOvertime: true, isRecorded: true),
        ],
        // 12-02 部分 4h
        "2026-12-02": [DraftEntry(taskID: 2, hours: 4, left: 4, work: "修 Bug", isRecorded: true)],
        // 12-03 无已入账（靠草稿或漏填）
    ]
    let pendingByDate: [String: [DraftEntry]] = [
        "2026-12-04": [DraftEntry(taskID: 3, hours: 3, left: 1, work: "明天计划草稿")],
    ]

    let summary = EffortCalendarLayout.summarizeMonth(
        cells: cells,
        today: today,
        recordedByDate: recordedByDate,
        pendingByDate: pendingByDate,
        isWorkday: { date in
            let wd = cal.component(.weekday, from: date)
            return wd != 1 && wd != 7
        },
        targetHours: { date in
            let wd = cal.component(.weekday, from: date)
            return (wd != 1 && wd != 7) ? 8 : 0
        },
        calendar: cal
    )

    #expect(summary.totalRecordedHours == 14)
    #expect(summary.totalPendingHours == 3)
    #expect(summary.totalOvertimeHours == 2)
    #expect(summary.loggedDayCount == 2)
    #expect(summary.entryCount == 3)
    #expect(summary.filledWorkdayCount == 1)
    #expect(summary.elapsedWorkdayCount == 3)
    #expect(summary.missingWorkdayCount == 1) // 12-03 漏填（12-02 是 partial）
    #expect(summary.totalWorkdayCount == 23)
}

@Test func effortCalendarCompactSnippetCollapsesWhitespace() {
    let raw = "1. 完成首页优化\n   2. 修复   状态同步问题\t\n"
    #expect(EffortCalendarLayout.compactWorkSnippet(raw) == "1. 完成首页优化 2. 修复 状态同步问题")
}

@MainActor @Test func logModelLoadsHistoricalMonthWithoutLosingLocalCache() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "zentao-month-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }

    let db = try AppDatabase(url: url, migrations: LogMigrations.all)
    let settings = SettingsStore(database: db)
    settings[LogKeys.scanMode] = .manualOnly
    let store = LogStore(db: db)

    store.add(Submission(id: nil, date: "2026-10-12", taskID: 101, hours: 8, left: 0, work: "十月需求开发", isOvertime: false, submittedAt: Date()))
    store.savePendingDrafts([DraftEntry(taskID: 102, hours: 2.5, left: 1, work: "十月草稿")], for: "2026-10-13")

    let workCalendar = WorkCalendar(database: db, settings: settings)
    let reminders = ReminderCenter()
    let scheduler = TaskScheduler(database: db, settings: settings, workCalendar: workCalendar, reminders: reminders)
    let context = PluginContext(
        database: db,
        settings: settings,
        reminders: reminders,
        workCalendar: workCalendar,
        providers: AIProviderStore(settings: settings),
        scheduler: scheduler,
        openPlugin: { _ in },
        openSettings: { _ in }
    )
    let model = LogModel(context: context)

    let octDate = makeDate(2026, 10, 12)
    await model.loadMonthRecorded(for: octDate)

    #expect(model.recordedEntries(forDateString: "2026-10-12").count == 1)
    #expect(model.recordedEntries(forDateString: "2026-10-12").first?.work == "十月需求开发")
    #expect(model.pendingEntries(forDateString: "2026-10-13").first?.work == "十月草稿")

    // 跳转到该历史日期时应能完整读取已提交和草稿
    await model.jumpToDaily(date: makeDate(2026, 10, 13))
    #expect(model.viewMode == .daily)
    #expect(model.dateString == "2026-10-13")
    #expect(model.pendingDrafts.first?.work == "十月草稿")

    // reloadLocalRecorded 仅刷新最近 7 天，不应误删已加载的历史月份缓存
    model.reloadLocalRecorded()
    #expect(model.recordedEntries(forDateString: "2026-10-12").count == 1)
}
