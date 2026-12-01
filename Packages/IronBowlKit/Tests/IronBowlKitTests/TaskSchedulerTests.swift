import Foundation
import Testing
@testable import IronBowlKit

@Test func taskScheduleWorkdaysSkipsWeekendsAndRespectsTodayCutoff() {
    let cal = Calendar(identifier: .gregorian)
    // 2026-11-25 是周三
    let wedBefore5 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 16, minute: 30))!
    let wedAfter5 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 5))!
    // 2026-11-27 是周五
    let friAfter5 = cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 17, minute: 1))!

    let schedule = TaskSchedule(kind: .workdays, hour: 17, minute: 0)
    let isWeekday: (Date) -> Bool = { date in
        let wd = cal.component(.weekday, from: date)
        return (2...6).contains(wd)
    }

    let next1 = schedule.nextRun(after: wedBefore5, isWorkday: isWeekday, calendar: cal)
    #expect(next1 == cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 0)))

    let next2 = schedule.nextRun(after: wedAfter5, isWorkday: isWeekday, calendar: cal)
    #expect(next2 == cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 17, minute: 0)))

    let next3 = schedule.nextRun(after: friAfter5, isWorkday: isWeekday, calendar: cal)
    // 跳过周六周日，推到下周一 2026-11-30 17:00
    #expect(next3 == cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 17, minute: 0)))
}

@MainActor @Test func taskScheduleWorkdaysUsesWorkCalendarOverrides() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "scheduler-cal-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    let workCal = WorkCalendar(database: db, settings: settings)

    let cal = Calendar.current
    let thu = cal.date(from: DateComponents(year: 2026, month: 11, day: 26))!
    let fri = cal.date(from: DateComponents(year: 2026, month: 11, day: 27))!
    let sat = cal.date(from: DateComponents(year: 2026, month: 11, day: 28))!

    // 周五设为放假，周六设为补班
    workCal.setOverride(fri, isOffDay: true, note: "调休")
    workCal.setOverride(sat, isOffDay: false, note: "补班")

    let schedule = TaskSchedule(kind: .workdays, hour: 17, minute: 0)
    let thuEvening = cal.date(bySettingHour: 18, minute: 0, second: 0, of: thu)!
    let next = schedule.nextRun(after: thuEvening, workCalendar: workCal, calendar: cal)
    #expect(next == cal.date(bySettingHour: 17, minute: 0, second: 0, of: sat))
}

@Test func taskScheduleDailyWeeklyAndIntervalCalculations() {
    let cal = Calendar(identifier: .gregorian)
    let wed = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 18, minute: 0))!

    let daily = TaskSchedule(kind: .daily, hour: 17, minute: 30)
    #expect(daily.nextRun(after: wed, isWorkday: { _ in true }, calendar: cal)
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 17, minute: 30)))

    // 每周仅周一(2)和周五(6) 09:30
    let weekly = TaskSchedule(kind: .weekly, hour: 9, minute: 30, weekdays: [2, 6])
    #expect(weekly.nextRun(after: wed, isWorkday: { _ in true }, calendar: cal)
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 9, minute: 30)))

    let interval = TaskSchedule(kind: .interval, intervalMinutes: 30)
    #expect(interval.nextRun(after: wed, isWorkday: { _ in true }, calendar: cal)
        == wed.addingTimeInterval(30 * 60))
}

@Test func evaluateDueHandlesGraceWindowMisfireAndDeduplication() {
    let cal = Calendar(identifier: .gregorian)
    let scheduledFor = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 0))!
    let schedule = TaskSchedule(kind: .workdays, hour: 17, minute: 0)
    let slot = schedule.slotKey(for: scheduledFor, calendar: cal)

    var task = ScheduledTask(
        id: "t1",
        name: "自动提交",
        actionID: "a1",
        isEnabled: true,
        schedule: schedule,
        misfirePolicy: .runIfMissedToday,
        nextRunAt: scheduledFor
    )

    // 到点前不触发
    let before = scheduledFor.addingTimeInterval(-10)
    #expect(TaskScheduler.evaluateDue(task: task, now: before, isWorkday: { _ in true }, calendar: cal) == .notDue)

    // 宽限期内（+30s）准点触发
    let onTime = scheduledFor.addingTimeInterval(30)
    if case .fire(let trigger, let fireAt, let fireSlot, _) =
        TaskScheduler.evaluateDue(task: task, now: onTime, isWorkday: { _ in true }, calendar: cal) {
        #expect(trigger == .scheduled)
        #expect(fireAt == scheduledFor)
        #expect(fireSlot == slot)
    } else {
        Issue.record("预期准点触发")
    }

    // 同槽位已触发过，不再重复触发，只推进下次时间
    task.lastFiredSlot = slot
    if case .advanceOnly(let next) = TaskScheduler.evaluateDue(task: task, now: onTime, isWorkday: { _ in true }, calendar: cal) {
        #expect(next > onTime)
    } else {
        Issue.record("预期同槽位仅推进时间")
    }

    // 超出宽限期但在同一天（17:45），开启补执行时触发 misfireCatchUp
    task.lastFiredSlot = nil
    let sameDayLate = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 45))!
    if case .fire(let trigger, _, _, _) =
        TaskScheduler.evaluateDue(task: task, now: sameDayLate, isWorkday: { _ in true }, calendar: cal) {
        #expect(trigger == .misfireCatchUp)
    } else {
        Issue.record("预期同日补执行")
    }

    // 策略为 skip 时同日迟到只推进不触发
    task.misfirePolicy = .skip
    if case .advanceOnly = TaskScheduler.evaluateDue(task: task, now: sameDayLate, isWorkday: { _ in true }, calendar: cal) {
    } else {
        Issue.record("预期 skip 策略不补跑")
    }

    // 跨天错过即使开启 runIfMissedToday 也不补跑昨天
    task.misfirePolicy = .runIfMissedToday
    let nextDay = cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 9, minute: 0))!
    if case .advanceOnly = TaskScheduler.evaluateDue(task: task, now: nextDay, isWorkday: { _ in true }, calendar: cal) {
    } else {
        Issue.record("预期跨天不补跑")
    }
}

@MainActor @Test func taskSchedulerSeedsOncePersistsAndExecutesManualRun() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "scheduler-run-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    let workCal = WorkCalendar(database: db, settings: settings)
    let scheduler = TaskScheduler(
        database: db,
        settings: settings,
        workCalendar: workCal,
        reminders: ReminderCenter()
    )

    var executedCount = 0
    scheduler.register(action: ScheduledTaskAction(
        id: "test.echo",
        title: "测试动作",
        subtitle: "用于单测",
        systemImage: "bolt",
        defaultName: "测试任务"
    ) { ctx in
        executedCount += 1
        return .succeeded(summary: "参数=\(ctx.string("k"))", detail: "ok")
    })

    // Seed 一次；删除后再次 seed 不会复活
    let seedID = "seed.test.1"
    scheduler.seedDefaultTaskIfNeeded({
        ScheduledTask(
            id: seedID,
            name: "默认测试任务",
            actionID: "test.echo",
            schedule: TaskSchedule(kind: .daily, hour: 17, minute: 0),
            notifyPolicy: .never,
            parameters: ["k": "v1"]
        )
    }, seedID: seedID)
    #expect(scheduler.tasks.count == 1)
    #expect(scheduler.tasks[0].nextRunAt != nil)

    await scheduler.runNow(taskID: seedID)
    #expect(executedCount == 1)
    #expect(scheduler.recentRuns.count == 1)
    #expect(scheduler.recentRuns[0].status == .succeeded)
    #expect(scheduler.recentRuns[0].trigger == .manual)
    #expect(scheduler.recentRuns[0].summary == "参数=v1")

    scheduler.deleteTask(id: seedID)
    #expect(scheduler.tasks.isEmpty)

    scheduler.seedDefaultTaskIfNeeded({
        ScheduledTask(id: seedID, name: "不应复活", actionID: "test.echo")
    }, seedID: seedID)
    #expect(scheduler.tasks.isEmpty)

    // 验证 core.shell 动作可执行
    let shellTask = ScheduledTask(
        id: "shell.1",
        name: "Echo 命令",
        actionID: TaskScheduler.coreShellActionID,
        isEnabled: false,
        notifyPolicy: .never,
        parameters: ["command": "printf 'ironbowl-ok'"]
    )
    scheduler.saveTask(shellTask)
    await scheduler.runNow(taskID: "shell.1")
    let shellRun = scheduler.recentRuns.first(where: { $0.taskID == "shell.1" })
    #expect(shellRun?.status == .succeeded)
    #expect(shellRun?.detail.contains("ironbowl-ok") == true)
}

@MainActor @Test func beforeWorkEndScheduleRespectsWorkdaysFlexOvertimeAndCrossMidnight() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "scheduler-workend-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.weekdaysKey] = [2, 3, 4, 5, 6]
    settings[WorkCalendar.startKey] = "09:00"
    settings[WorkCalendar.endKey] = "18:00"
    settings[WorkCalendar.flexMinutesKey] = 30

    let workCal = WorkCalendar(database: db, settings: settings)
    let cal = Calendar.current
    let schedule = TaskSchedule(kind: .beforeWorkEnd, minutesBeforeWorkEnd: 5)

    // 周三 2026-11-25 10:00 -> 当天下班前 5 分钟（17:55）
    let wedMorning = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 0))!
    #expect(schedule.nextRun(after: wedMorning, workCalendar: workCal, calendar: cal)
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 55)))

    // 周三 17:56 -> 推进到周四 17:55
    let wedLate = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 56))!
    #expect(schedule.nextRun(after: wedLate, workCalendar: workCal, calendar: cal)
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 17, minute: 55)))

    // 周四 08:40 弹性打卡 -> 下班提前 20 分钟至 17:40，触发提前到 17:35
    let thu = cal.date(from: DateComponents(year: 2026, month: 11, day: 26))!
    let thuClockIn = cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 8, minute: 40))!
    workCal.setClockIn(thuClockIn, on: thu)
    let thuMorning = cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 10, minute: 0))!
    #expect(schedule.nextRun(after: thuMorning, workCalendar: workCal, calendar: cal)
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 17, minute: 35)))

    // 周四计划加班 2 小时 -> 下班顺延至 19:40，触发顺延到 19:35
    workCal.setOvertimeHours(2.0, on: thu)
    let thuEvening = cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 18, minute: 0))!
    #expect(schedule.nextRun(after: thuEvening, workCalendar: workCal, calendar: cal)
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 19, minute: 35)))

    // 周五 2026-11-27 计划加班 6.5 小时（次日 00:30 下班）-> 周六 00:10 查询应命中周六 00:25
    let fri = cal.date(from: DateComponents(year: 2026, month: 11, day: 27))!
    workCal.setOvertimeHours(6.5, on: fri)
    let satMidnight = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 0, minute: 10))!
    #expect(schedule.nextRun(after: satMidnight, workCalendar: workCal, calendar: cal)
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 0, minute: 25)))

    // 清除周五加班，将周六设为补班、下周一设为调休放假
    workCal.setOvertimeHours(0, on: fri)
    let sat = cal.date(from: DateComponents(year: 2026, month: 11, day: 28))!
    let mon = cal.date(from: DateComponents(year: 2026, month: 11, day: 30))!
    workCal.setOverride(sat, isOffDay: false, note: "补班")
    workCal.setOverride(mon, isOffDay: true, note: "调休")
    let friEvening = cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 18, minute: 0))!
    #expect(schedule.nextRun(after: friEvening, workCalendar: workCal, calendar: cal)
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 17, minute: 55)))
}

@Test func taskScheduleLegacyJSONDecodesWithoutMinutesBeforeWorkEnd() throws {
    let legacyJSON = #"{"kind":"workdays","hour":17,"minute":0,"weekdays":[2,3,4,5,6],"intervalMinutes":60}"#
    let decoded = try JSONDecoder().decode(TaskSchedule.self, from: Data(legacyJSON.utf8))
    #expect(decoded.kind == .workdays)
    #expect(decoded.hour == 17)
    #expect(decoded.minute == 0)
    #expect(decoded.minutesBeforeWorkEnd == 5)
}

@Test func evaluateDueHandlesBeforeWorkEndOnTimeCatchUpAndHolidaySkip() {
    let cal = Calendar(identifier: .gregorian)
    let scheduledFor = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 55))!
    let schedule = TaskSchedule(kind: .beforeWorkEnd, minutesBeforeWorkEnd: 5)
    let workEnd: (Date) -> Date? = { day in
        cal.date(bySettingHour: 18, minute: 0, second: 0, of: day)
    }

    let task = ScheduledTask(
        id: "clockout.eval",
        name: "打卡提醒",
        actionID: TaskScheduler.coreClockOutReminderActionID,
        isEnabled: true,
        schedule: schedule,
        misfirePolicy: .runIfMissedToday,
        nextRunAt: scheduledFor
    )

    // 准点宽限期内
    let onTime = scheduledFor.addingTimeInterval(60)
    if case .fire(let trigger, _, _, _) = TaskScheduler.evaluateDue(
        task: task,
        now: onTime,
        isWorkday: { _ in true },
        workEndOnDay: workEnd,
        calendar: cal
    ) {
        #expect(trigger == .scheduled)
    } else {
        Issue.record("预期准点触发")
    }

    // 同日迟到且今天仍为工作日 -> 补执行
    let sameDayLate = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 18, minute: 10))!
    if case .fire(let trigger, _, _, _) = TaskScheduler.evaluateDue(
        task: task,
        now: sameDayLate,
        isWorkday: { _ in true },
        workEndOnDay: workEnd,
        calendar: cal
    ) {
        #expect(trigger == .misfireCatchUp)
    } else {
        Issue.record("预期同日补执行")
    }

    // 今天变成非工作日 -> 不补跑，仅推进
    if case .advanceOnly = TaskScheduler.evaluateDue(
        task: task,
        now: sameDayLate,
        isWorkday: { day in !cal.isDate(day, inSameDayAs: sameDayLate) },
        workEndOnDay: workEnd,
        calendar: cal
    ) {
    } else {
        Issue.record("预期非工作日跳过补跑")
    }
}

@MainActor @Test func clockOutReminderActionResolvesPersistentStyleAndRecordsSingleHistory() async throws {
    #expect(TaskScheduler.resolveClockOutStyle(configured: .system, keepVisible: true) == .cornerCard)
    #expect(TaskScheduler.resolveClockOutStyle(configured: .centerDialog, keepVisible: true) == .centerDialog)
    #expect(TaskScheduler.resolveClockOutStyle(configured: .system, keepVisible: false) == .system)

    let url = FileManager.default.temporaryDirectory.appending(path: "scheduler-clockout-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    let workCal = WorkCalendar(database: db, settings: settings)
    let reminders = ReminderCenter(database: db)
    let scheduler = TaskScheduler(
        database: db,
        settings: settings,
        workCalendar: workCal,
        reminders: reminders
    )

    let task = ScheduledTask(
        id: "test.clockout",
        name: "打卡提醒",
        actionID: TaskScheduler.coreClockOutReminderActionID,
        isEnabled: false,
        schedule: TaskSchedule(kind: .beforeWorkEnd, minutesBeforeWorkEnd: 5),
        notifyStyle: .system,
        parameters: [
            "title": "下班打卡提醒",
            "message": "",
            "keepVisible": "true",
            "snoozeMinutes": "5",
        ]
    )
    scheduler.saveTask(task)
    await scheduler.runNow(taskID: task.id)
    reminders.dismiss(id: "scheduler.clockout.\(task.id)")

    #expect(scheduler.recentRuns.first?.status == .succeeded)
    #expect(reminders.history.count == 1)
    #expect(reminders.history[0].source == .scheduler)
    #expect(reminders.history[0].style == .cornerCard)
    #expect(reminders.history[0].title == "下班打卡提醒")

    // dismissActiveClockOutReminders 应能清理全部打卡提醒弹窗
    await scheduler.runNow(taskID: task.id)
    scheduler.dismissActiveClockOutReminders()
}

@MainActor @Test func beforeWorkEndAndClockOutReminderTriggerOnWeekendOvertime() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "scheduler-weekend-ot-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.weekdaysKey] = [2, 3, 4, 5, 6]
    settings[WorkCalendar.startKey] = "09:00"
    settings[WorkCalendar.endKey] = "18:00"
    settings[WorkCalendar.lunchMinutesKey] = 60

    let workCal = WorkCalendar(database: db, settings: settings)
    let reminders = ReminderCenter(database: db)
    let scheduler = TaskScheduler(
        database: db,
        settings: settings,
        workCalendar: workCal,
        reminders: reminders
    )

    let cal = Calendar.current
    // 2026-11-28 为周六
    let satMorning = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 10, minute: 0))!
    let clockIn = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 9, minute: 44))!
    workCal.setClockIn(clockIn, on: satMorning)

    let task = ScheduledTask(
        id: "weekend.clockout",
        name: "打卡提醒",
        actionID: TaskScheduler.coreClockOutReminderActionID,
        isEnabled: true,
        schedule: TaskSchedule(kind: .beforeWorkEnd, minutesBeforeWorkEnd: 5),
        misfirePolicy: .runIfMissedToday,
        notifyStyle: .cornerCard
    )
    scheduler.saveTask(task, now: satMorning)

    // 1. 周六未设置加班：跳过周六，下一次为下周一 11-30 17:55
    let nextWithoutOT = scheduler.tasks.first(where: { $0.id == task.id })?.nextRunAt
    #expect(nextWithoutOT == cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 17, minute: 55)))

    // 2. 周六设置加班 4h（09:44 + 4h = 13:44 下班），重算后应在周六 13:39 触发
    workCal.setOvertimeHours(4, on: satMorning)
    scheduler.recomputeNextRuns(now: satMorning)
    let expectedFire = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 13, minute: 39))!
    #expect(scheduler.tasks.first(where: { $0.id == task.id })?.nextRunAt == expectedFire)

    // 3. 到点 tick() 正常触发下班打卡提醒并记录历史
    scheduler.tick(now: expectedFire.addingTimeInterval(10))
    try await Task.sleep(for: .milliseconds(150))
    reminders.dismiss(id: "scheduler.clockout.\(task.id)")
    #expect(scheduler.recentRuns.first(where: { $0.taskID == task.id })?.status == .succeeded)
    #expect(reminders.history.contains(where: { $0.reminderID == "scheduler.clockout.\(task.id)" }))

    // 4. 清除加班后重算回下周一
    workCal.setOvertimeHours(0, on: satMorning)
    scheduler.recomputeNextRuns(now: satMorning)
    #expect(scheduler.tasks.first(where: { $0.id == task.id })?.nextRunAt
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 17, minute: 55)))
}

@MainActor @Test func clockOutReminderAutoDismissesAndCancelsSnoozeWhenOvertimeDefersWorkEnd() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "scheduler-ot-dismiss-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.weekdaysKey] = [2, 3, 4, 5, 6]
    settings[WorkCalendar.startKey] = "09:00"
    settings[WorkCalendar.endKey] = "18:00"

    let workCal = WorkCalendar(database: db, settings: settings)
    let reminders = ReminderCenter(database: db)
    var openedOvertimeEditorCount = 0
    let scheduler = TaskScheduler(
        database: db,
        settings: settings,
        workCalendar: workCal,
        reminders: reminders,
        openOvertimeEditor: { openedOvertimeEditorCount += 1 }
    )

    let cal = Calendar.current
    // 周三 2026-11-25 17:55 准点触发下班前 5 分钟提醒
    let wed1750 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 50))!
    let wed1755 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 55, second: 10))!
    let wed1756 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 56))!
    let wed1955 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 19, minute: 55))!

    let task = ScheduledTask(
        id: "workday.clockout.ot",
        name: "打卡提醒",
        actionID: TaskScheduler.coreClockOutReminderActionID,
        isEnabled: true,
        schedule: TaskSchedule(kind: .beforeWorkEnd, minutesBeforeWorkEnd: 5),
        misfirePolicy: .runIfMissedToday,
        notifyStyle: .cornerCard,
        parameters: [
            "title": "下班打卡提醒",
            "message": "",
            "keepVisible": "true",
            "snoozeMinutes": "5",
        ]
    )
    let reminderID = TaskScheduler.clockOutReminderID(for: task.id)
    scheduler.saveTask(task, now: wed1750)

    // 1. 到 17:55 弹出桌面下班提醒卡片
    scheduler.tick(now: wed1755)
    try await Task.sleep(for: .milliseconds(150))
    #expect(reminders.isPresenting(id: reminderID))
    #expect(reminders.unreadCount == 1)

    // 2. 未改变当日下班时间的无关重算不会误关卡片
    scheduler.recomputeNextRuns(now: wed1756)
    #expect(reminders.isPresenting(id: reminderID))

    // 3. 用户去软件点了今日加班 +2 小时（下班顺延到 20:00）
    workCal.setOvertimeHours(2.0, on: wed1756)
    scheduler.recomputeNextRuns(now: wed1756)

    // 旧桌面卡片应立即消失、历史标记为已处理，且下次触发时间顺延到 19:55
    #expect(!reminders.isPresenting(id: reminderID))
    #expect(reminders.unreadCount == 0)
    #expect(reminders.history.first?.handledActionTitle == "已设加班，顺延至 20:00")
    #expect(scheduler.tasks.first(where: { $0.id == task.id })?.nextRunAt == wed1955)

    // 4. 到了新下班前 5 分钟（19:55）会再次触发提醒
    scheduler.tick(now: wed1955.addingTimeInterval(10))
    try await Task.sleep(for: .milliseconds(150))
    #expect(reminders.isPresenting(id: reminderID))
    #expect(reminders.history.first?.message.contains("20:00") == true)

    // 5. 若用户先点「5 分钟后」延后，再把加班从 2h 改到 3h（21:00），延后定时器应被自动取消
    let content = scheduler.makeClockOutReminderContent(
        taskID: task.id,
        title: "下班打卡提醒",
        customMessage: "",
        resolvedMessage: "test",
        keepVisible: true,
        snoozeMinutes: 5,
        configuredStyle: .cornerCard
    )
    let snoozeAction = try #require(content.actions.first(where: { $0.id == "snooze" }))
    let overtimeAction = try #require(content.actions.first(where: { $0.id == "overtime" }))
    #expect(content.actions.map(\.id) == ["snooze", "overtime", "done"])

    reminders.dismiss(id: reminderID)
    snoozeAction.handler()
    #expect(scheduler.hasPendingSnoozeReminder(taskID: task.id))

    let wed1956 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 19, minute: 56))!
    workCal.setOvertimeHours(3.0, on: wed1956)
    scheduler.recomputeNextRuns(now: wed1956)
    #expect(!scheduler.hasPendingSnoozeReminder(taskID: task.id))
    #expect(scheduler.tasks.first(where: { $0.id == task.id })?.nextRunAt
        == cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 20, minute: 55)))

    // 6. 点击卡片上的「我要加班」会触发打开加班设置回调并取消延后
    snoozeAction.handler()
    #expect(scheduler.hasPendingSnoozeReminder(taskID: task.id))
    overtimeAction.handler()
    #expect(openedOvertimeEditorCount == 1)
    #expect(!scheduler.hasPendingSnoozeReminder(taskID: task.id))
}

@MainActor @Test func clockOutReminderRefreshesInWindowAndDismissesWhenWeekendOvertimeCleared() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "scheduler-ot-edge-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.weekdaysKey] = [2, 3, 4, 5, 6]
    settings[WorkCalendar.startKey] = "09:00"
    settings[WorkCalendar.endKey] = "18:00"

    let workCal = WorkCalendar(database: db, settings: settings)
    let reminders = ReminderCenter(database: db)
    let scheduler = TaskScheduler(
        database: db,
        settings: settings,
        workCalendar: workCal,
        reminders: reminders
    )

    let cal = Calendar.current
    // 场景 A：已过 18:00 到 18:27 才补设 +0.5h（新下班 18:30，触发点 18:25 <= 18:27），卡片保留并原地刷新不新增历史
    let wed1755 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 55))!
    let wed1827 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 18, minute: 27))!
    let task = ScheduledTask(
        id: "edge.clockout",
        name: "打卡提醒",
        actionID: TaskScheduler.coreClockOutReminderActionID,
        isEnabled: true,
        schedule: TaskSchedule(kind: .beforeWorkEnd, minutesBeforeWorkEnd: 5),
        notifyStyle: .cornerCard
    )
    let reminderID = TaskScheduler.clockOutReminderID(for: task.id)
    scheduler.saveTask(task, now: wed1755.addingTimeInterval(-60))

    await scheduler.runNow(taskID: task.id, now: wed1755)
    #expect(reminders.isPresenting(id: reminderID))
    #expect(reminders.history.count == 1)

    workCal.setOvertimeHours(0.5, on: wed1827)
    scheduler.recomputeNextRuns(now: wed1827)
    #expect(reminders.isPresenting(id: reminderID))
    #expect(reminders.history.count == 1)
    reminders.dismiss(id: reminderID)

    // 场景 B：周六设加班触发提醒后取消加班，活跃提醒应立即关闭并标为已处理
    let sat1339 = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 13, minute: 39))!
    let sat0944 = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 9, minute: 44))!
    workCal.setClockIn(sat0944, on: sat1339)
    workCal.setOvertimeHours(4.0, on: sat1339)
    await scheduler.runNow(taskID: task.id, now: sat1339)
    #expect(reminders.isPresenting(id: reminderID))

    workCal.setOvertimeHours(0, on: sat1339)
    scheduler.recomputeNextRuns(now: sat1339.addingTimeInterval(60))
    #expect(!reminders.isPresenting(id: reminderID))
    #expect(reminders.history.first?.handledActionTitle == "今日已无下班安排")
}

@MainActor @Test func healthReminderSilencesForNonWorkdayMeetingsClockOutAndWorkHours() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "scheduler-health-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.weekdaysKey] = [2, 3, 4, 5, 6]
    settings[WorkCalendar.startKey] = "09:00"
    settings[WorkCalendar.endKey] = "18:00"
    settings[WorkCalendar.flexMinutesKey] = 0

    let workCal = WorkCalendar(database: db, settings: settings)
    let reminders = ReminderCenter(database: db)
    let cal = Calendar.current

    let wed1000 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 0))!
    let wed1030 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 30))!
    var ongoingMeeting: MeetingEvent? = MeetingEvent(
        id: "m1",
        title: "需求评审会",
        startDate: wed1000.addingTimeInterval(-600),
        endDate: wed1030
    )

    let scheduler = TaskScheduler(
        database: db,
        settings: settings,
        workCalendar: workCal,
        reminders: reminders,
        ongoingMeetingProvider: { _ in ongoingMeeting }
    )

    let waterTask = HealthReminderPresetKind.water.makeDefaultTask(isEnabled: true)
    let reminderID = TaskScheduler.healthReminderID(for: waterTask.id)

    // 1. 会议进行中：evaluateHealthQuietReason 返回 .inMeeting，定时触发静默跳过不弹窗
    let quiet1 = scheduler.evaluateHealthQuietReason(at: wed1000)
    #expect(quiet1 == .inMeeting(title: "需求评审会", endDate: wed1030))

    var dueTask = waterTask
    dueTask.nextRunAt = wed1000
    scheduler.saveTask(dueTask, now: wed1000.addingTimeInterval(-3600))
    // 手动修正 nextRunAt 为 wed1000 以验证定时 tick
    var storedTask = try #require(scheduler.tasks.first(where: { $0.id == waterTask.id }))
    storedTask.nextRunAt = wed1000
    TaskSchedulerStore(db: db).saveTask(storedTask)
    scheduler.recomputeNextRuns(now: wed1000.addingTimeInterval(-60))
    // 直接使用 interval 任务设到 1 分钟前再 tick
    storedTask.nextRunAt = wed1000
    storedTask.lastFiredSlot = nil
    TaskSchedulerStore(db: db).saveTask(storedTask)

    // 2. 上班前 / 下班后非工作时段静默
    ongoingMeeting = nil
    let wed0830 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 8, minute: 30))!
    let wed1830 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 18, minute: 30))!
    if case .outsideWorkHours = scheduler.evaluateHealthQuietReason(at: wed0830) {
    } else {
        Issue.record("预期上班前处于非工作时段静默")
    }
    if case .outsideWorkHours = scheduler.evaluateHealthQuietReason(at: wed1830) {
    } else {
        Issue.record("预期下班后处于非工作时段静默")
    }

    // 3. 休息日未加班静默，设置休息日加班并在加班窗口内允许提醒
    let sat1000 = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 10, minute: 0))!
    if case .nonWorkday = scheduler.evaluateHealthQuietReason(at: sat1000) {
    } else {
        Issue.record("预期周末未加班自动静默")
    }
    workCal.setOvertimeHours(4.0, on: sat1000)
    #expect(scheduler.evaluateHealthQuietReason(at: sat1000) == nil)

    // 4. 检测到已打下班卡：立即静默，且关闭活跃健康提醒
    let wed1750 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 50))!
    let wed1755 = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 17, minute: 55))!
    workCal.saveAttendance(AttendanceRecord(
        date: WorkCalendar.dayString(wed1750),
        clockIn: cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 9, minute: 0)),
        clockOut: wed1750
    ), notifyExternal: false)
    #expect(scheduler.evaluateHealthQuietReason(at: wed1755) == .clockedOut(at: wed1750))

    // 5. 手动试跑在静默期也允许强制预览，并在执行详情标明当前静默状态；收到下班卡通知可自动消卡
    await scheduler.runNow(taskID: waterTask.id, now: wed1755)
    #expect(reminders.isPresenting(id: reminderID))
    let manualRun = scheduler.recentRuns.first(where: { $0.taskID == waterTask.id })
    #expect(manualRun?.status == .succeeded)
    #expect(manualRun?.detail.contains("手动试跑已强制预览") == true)

    scheduler.dismissActiveClockOutReminders()
    #expect(!reminders.isPresenting(id: reminderID))

    // 6. 正常工作时段且无会议、无下班卡时：evaluateHealthQuietReason 返回 nil，action 定时触发正常弹窗
    let thu1430 = cal.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 14, minute: 30))!
    #expect(scheduler.evaluateHealthQuietReason(at: thu1430) == nil)
    let healthAction = try #require(scheduler.action(id: TaskScheduler.coreHealthReminderActionID))
    let dueCtx = ScheduledTaskExecutionContext(
        task: waterTask,
        trigger: .scheduled,
        scheduledFor: thu1430,
        now: thu1430,
        parameters: waterTask.parameters
    )
    let normalOutcome = await healthAction.execute(dueCtx)
    #expect(normalOutcome.status == .succeeded)
    #expect(reminders.isPresenting(id: reminderID))
    reminders.dismiss(id: reminderID)

    // 7. 定时触发遇到会议中时，返回 .skipped 且不弹窗
    ongoingMeeting = MeetingEvent(
        id: "m2",
        title: "周会",
        startDate: thu1430.addingTimeInterval(-300),
        endDate: thu1430.addingTimeInterval(1500)
    )
    let quietOutcome = await healthAction.execute(dueCtx)
    #expect(quietOutcome.status == .skipped)
    #expect(quietOutcome.summary.contains("周会"))
    #expect(!reminders.isPresenting(id: reminderID))
}
