import Foundation
import GRDB
import Testing
@testable import IronBowlKit

private func time(_ day: String, _ hhmm: String, second: Int = 0) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .current
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f.date(from: "\(day) \(hhmm):\(String(format: "%02d", second))")!
}

@Test func parsesDwsAuthStatusUserID() throws {
    let out = #"{"version_check":{"current":"v1.0.69"},"success":true,"authenticated":true,"user_id":"1923436165883676","user_name":"沈昆"}"#
    #expect(try DingTalkAttendance.parseUserID(out) == "1923436165883676")
    #expect(throws: DingTalkAttendanceError.notLoggedIn) {
        try DingTalkAttendance.parseUserID(#"{"success":true,"authenticated":false}"#)
    }
}

@Test func parsesEarliestOnDutyClockInFromCheckResult() throws {
    // 截取自 dws attendance +check-result 的真实输出结构（毫秒时间戳）。
    let out = """
    {"ok":true,"outcome":"success","data":{"count":3,"records":[
      {"checkType":"OffDuty","timeResult":"Normal","userCheckTime":1795521942000,"planCheckTime":1795512600000},
      {"checkType":"OnDuty","timeResult":"Normal","userCheckTime":1795566558000,"planCheckTime":1795566600000},
      {"checkType":"OnDuty","timeResult":"Normal","userCheckTime":1795566600000}
    ]},"meta":{"count":3}}
    """
    let clockIn = try DingTalkAttendance.parseOnDutyClockIn(out)
    #expect(clockIn == Date(timeIntervalSince1970: 1795566558))
}

@Test func checkResultWithoutClockInReturnsNil() throws {
    let notSigned = #"{"ok":true,"data":{"records":[{"checkType":"OnDuty","timeResult":"NotSigned"}]}}"#
    #expect(try DingTalkAttendance.parseOnDutyClockIn(notSigned) == nil)
    #expect(try DingTalkAttendance.parseOnDutyClockIn(#"{"ok":true,"data":{"count":0,"records":[]}}"#) == nil)
    #expect(throws: DingTalkAttendanceError.self) {
        try DingTalkAttendance.parseOnDutyClockIn("not json")
    }
}

@Test func flexOffsetFollowsClockInWithinLimit() {
    let day = "2026-11-25"
    let start = time(day, "08:30")
    func offset(_ hhmm: String, second: Int = 0) -> TimeInterval {
        WorkCalendar.flexOffset(clockIn: time(day, hhmm, second: second), plannedStart: start, flexMinutes: 30)
    }
    #expect(offset("08:00") == -1800)          // 8 点到 → 17:00 走
    #expect(offset("09:00") == 1800)           // 9 点到 → 18:00 走
    #expect(offset("08:57") == 27 * 60)        // 8:57 到 → 17:57 走
    #expect(offset("08:29", second: 18) == -60) // 按分钟计，忽略秒
    #expect(offset("07:40") == -1800)          // 早于弹性范围按最早算
    #expect(offset("09:20") == 1800)           // 晚于弹性范围按最晚算
    #expect(WorkCalendar.flexOffset(clockIn: time(day, "09:00"), plannedStart: start, flexMinutes: 0) == 0)
}

@MainActor @Test func workEndUsesStoredClockIn() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ironbowl-attendance-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.startKey] = "08:30"
    settings[WorkCalendar.endKey] = "17:30"
    settings[WorkCalendar.flexMinutesKey] = 30
    let cal = WorkCalendar(database: db, settings: settings)
    let day = time("2026-11-25", "12:00")

    #expect(cal.workEnd(on: day) == time("2026-11-25", "17:30"))
    #expect(cal.onWorkTimeText(on: day) == "08:30")
    #expect(cal.scheduleText(on: day) == "08:30–17:30")

    cal.setClockIn(time("2026-11-25", "08:12", second: 40), on: day)
    #expect(cal.workEnd(on: day) == time("2026-11-25", "17:12"))
    #expect(cal.workStart(on: day) == time("2026-11-25", "08:12"))
    #expect(cal.onWorkTimeText(on: day) == "08:12")
    #expect(cal.scheduleText(on: day) == "打卡 08:12 · 17:12 下班")

    // 打卡早于弹性下限时，onWorkTimeText 仍展示实际打卡时间。
    cal.setClockIn(time("2026-11-25", "07:45"), on: day)
    #expect(cal.onWorkTimeText(on: day) == "07:45")
    #expect(cal.workEnd(on: day) == time("2026-11-25", "17:00"))

    // 重新打开数据库后仍然生效。
    let reopened = WorkCalendar(database: db, settings: settings)
    #expect(reopened.workEnd(on: day) == time("2026-11-25", "17:00"))
    #expect(reopened.onWorkTimeText(on: day) == "07:45")
    // 别的日期不受影响。
    #expect(reopened.workEnd(on: time("2026-11-26", "12:00")) == time("2026-11-26", "17:30"))
    #expect(reopened.onWorkTimeText(on: time("2026-11-26", "12:00")) == "08:30")

    cal.setClockIn(nil, on: day)
    #expect(cal.workEnd(on: day) == time("2026-11-25", "17:30"))
    #expect(cal.onWorkTimeText(on: day) == "08:30")
}

@Test func remainingTimeTextFormatsHumanReadableDurations() {
    let base = time("2026-11-26", "09:00")
    #expect(remainingTimeText(to: time("2026-11-26", "17:25"), from: base) == "8小时25分")
    #expect(remainingTimeText(to: time("2026-11-26", "11:00"), from: base) == "2小时")
    #expect(remainingTimeText(to: time("2026-11-26", "09:23"), from: base) == "23分钟")
    #expect(remainingTimeText(to: time("2026-11-26", "09:00", second: 30), from: base) == "不到1分钟")
    #expect(remainingTimeText(to: base, from: base) == "0分钟")
    #expect(remainingTimeText(to: time("2026-11-26", "08:50"), from: base) == "0分钟")
}

@Test func countdownFormatsCompactDurations() {
    let base = time("2026-11-26", "09:00")
    let samples = [
        (time("2026-11-26", "14:44"), "5小时44分"),
        (time("2026-11-26", "10:05"), "1小时5分"),
        (time("2026-11-26", "11:00"), "2小时"),
        (time("2026-11-26", "09:23"), "23分"),
        (time("2026-11-26", "09:00", second: 30), "不到1分"),
        (base, "0分"),
        (time("2026-11-26", "08:50"), "0分"),
    ]
    for (target, expected) in samples {
        let text = countdown(to: target, from: base)
        #expect(text == expected)
        #expect(!text.contains(":"))
    }
}

// MARK: 容错

@Test func classifiesDwsFailures() {
    // 真实输出：未登录时调用考勤命令（退出码 5，错误 JSON 在 stdout）。
    let notLoggedIn = #"{"ok":false,"outcome":"failure","error":{"type":"internal","exit_code":5,"upstream_code":"UNCLASSIFIED","message":"[UNCLASSIFIED] resolve access token: [REDACTED] access token: [REDACTED] secure data file: open /tmp/.dws/.data: no such file or directory"}}"#
    #expect(DingTalkAttendance.classifyFailure(status: 5, stdout: notLoggedIn, stderr: "") == .notLoggedIn)
    #expect(DingTalkAttendance.classifyFailure(status: 2, stdout: "", stderr: #"{"ok":false,"error":{"category":"auth","message":"token expired"}}"#) == .notLoggedIn)
    // npm 版找不到 node。
    #expect(DingTalkAttendance.classifyFailure(status: 127, stdout: "", stderr: "env: node: No such file or directory") == .nodeMissing)
    #expect(DingTalkAttendance.classifyFailure(status: 1, stdout: #"{"ok":false,"error":{"category":"api","message":"权限不足，需要考勤管理员"}}"#, stderr: "")
        == .noPermission("权限不足，需要考勤管理员"))
    #expect(DingTalkAttendance.classifyFailure(status: 1, stdout: "", stderr: "dial tcp: lookup mcp-gw.dingtalk.com: no such host")
        == .network("dial tcp: lookup mcp-gw.dingtalk.com: no such host"))
    #expect(DingTalkAttendance.classifyFailure(status: 1, stdout: "boom", stderr: "") == .cliFailed("boom"))
    #expect(DingTalkAttendanceError.notLoggedIn.needsUserAction)
    #expect(!DingTalkAttendanceError.timedOut.needsUserAction)
}

/// 写一个假的 dws 脚本，按子命令输出固定内容。
private func fakeDws(auth: String, attendance: String = #"{"ok":true,"data":{"records":[]}}"#, exitCode: Int = 0) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "fake-dws-\(UUID().uuidString)")
    let script = """
    #!/bin/sh
    if [ "$1" = "auth" ]; then cat <<'JSON'
    \(auth)
    JSON
    exit \(exitCode); fi
    cat <<'JSON'
    \(attendance)
    JSON
    exit \(exitCode)
    """
    try script.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

@MainActor private func makeCalendar(dws: URL) throws -> (WorkCalendar, URL) {
    let url = FileManager.default.temporaryDirectory.appending(path: "ironbowl-attendance-\(UUID().uuidString).sqlite")
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.startKey] = "08:30"
    settings[WorkCalendar.endKey] = "17:30"
    settings[WorkCalendar.dingtalkPathKey] = dws.path
    return (WorkCalendar(database: db, settings: settings), url)
}

@MainActor @Test func syncFallsBackWhenNotLoggedIn() async throws {
    let dws = try fakeDws(auth: #"{"success":true,"authenticated":false,"message":"未登录"}"#)
    let (cal, db) = try makeCalendar(dws: dws)
    defer { try? FileManager.default.removeItem(at: dws); try? FileManager.default.removeItem(at: db) }
    let today = Date()
    await cal.syncAttendance(for: today)
    #expect(cal.attendanceIssue == .notLoggedIn)
    #expect(cal.clockIn(on: today) == nil)
    #expect(cal.workEnd(on: today) == cal.time("17:30", on: today))
}

@MainActor @Test func syncReportsMissingNode() async throws {
    let dws = try fakeDws(auth: "env: node: No such file or directory", exitCode: 127)
    let (cal, db) = try makeCalendar(dws: dws)
    defer { try? FileManager.default.removeItem(at: dws); try? FileManager.default.removeItem(at: db) }
    await cal.syncAttendance()
    #expect(cal.attendanceIssue == .nodeMissing)
}

@MainActor @Test func syncStoresClockInAndClearsIssue() async throws {
    let day = time("2026-11-25", "12:00")
    let ms = Int64(time("2026-11-25", "08:47").timeIntervalSince1970 * 1000)
    let dws = try fakeDws(auth: #"{"authenticated":true,"user_id":"u1"}"#,
                          attendance: #"{"ok":true,"data":{"records":[{"checkType":"OnDuty","timeResult":"Normal","userCheckTime":\#(ms)}]}}"#)
    let (cal, db) = try makeCalendar(dws: dws)
    defer { try? FileManager.default.removeItem(at: dws); try? FileManager.default.removeItem(at: db) }
    await cal.syncAttendance(for: day)
    #expect(cal.attendanceIssue == nil)
    #expect(cal.workEnd(on: day) == time("2026-11-25", "17:47"))
}

// MARK: 加班与实际下班时间

@MainActor @Test func effectiveWorkEndDelaysByOvertimeWhileKeepingSplitBoundary() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ironbowl-overtime-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.startKey] = "08:30"
    settings[WorkCalendar.endKey] = "17:30"
    settings[WorkCalendar.flexMinutesKey] = 30
    let cal = WorkCalendar(database: db, settings: settings)
    let day = time("2026-11-25", "12:00")
    let otherDay = time("2026-11-26", "12:00")

    // 1. 无打卡 + 加班 2h
    cal.setOvertimeHours(2, on: day)
    #expect(cal.overtimeHours(on: day) == 2)
    #expect(cal.workEnd(on: day) == time("2026-11-25", "17:30"))
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-25", "19:30"))
    #expect(cal.offWorkTimeText(on: day) == "19:30")
    #expect(cal.scheduleText(on: day) == "08:30–19:30（加班 2h）")

    // 2. 有打卡（08:12）+ 加班 2h
    cal.setClockIn(time("2026-11-25", "08:12"), on: day)
    #expect(cal.workEnd(on: day) == time("2026-11-25", "17:12"))
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-25", "19:12"))
    #expect(cal.offWorkTimeText(on: day) == "19:12")
    #expect(cal.scheduleText(on: day) == "打卡 08:12 · 19:12 下班（加班 2h）")

    // 3. 小数加班与跨零点
    cal.setClockIn(nil, on: day)
    cal.setOvertimeHours(1.5, on: day)
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-25", "19:00"))
    #expect(cal.scheduleText(on: day) == "08:30–19:00（加班 1.5h）")

    cal.setOvertimeHours(7, on: day)
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-26", "00:30"))
    #expect(cal.offWorkTimeText(on: day) == "次日 00:30")

    // 4. 持久化与日期隔离
    let reopened = WorkCalendar(database: db, settings: settings)
    #expect(reopened.overtimeHours(on: day) == 7)
    #expect(reopened.effectiveWorkEnd(on: day) == time("2026-11-26", "00:30"))
    #expect(reopened.overtimeHours(on: otherDay) == 0)
    #expect(reopened.effectiveWorkEnd(on: otherDay) == time("2026-11-26", "17:30"))

    // 5. 清零后恢复正常下班时间
    cal.setOvertimeHours(0, on: day)
    #expect(cal.overtimeHours(on: day) == 0)
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-25", "17:30"))
    #expect(cal.offWorkTimeText(on: day) == "17:30")
    #expect(cal.scheduleText(on: day) == "08:30–17:30")
}

@MainActor @Test func overtimeToggleAndAdjustFollowStepAndBounds() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ironbowl-overtime-toggle-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.startKey] = "08:30"
    settings[WorkCalendar.endKey] = "17:30"
    let cal = WorkCalendar(database: db, settings: settings)
    let day = time("2026-11-25", "12:00")

    // toggle 选中、再点清零、切到其他预设
    cal.toggleOvertimeHours(2, on: day)
    #expect(cal.overtimeHours(on: day) == 2)
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-25", "19:30"))

    cal.toggleOvertimeHours(2, on: day)
    #expect(cal.overtimeHours(on: day) == 0)
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-25", "17:30"))

    cal.toggleOvertimeHours(3, on: day)
    #expect(cal.overtimeHours(on: day) == 3)
    cal.toggleOvertimeHours(1, on: day)
    #expect(cal.overtimeHours(on: day) == 1)
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-25", "18:30"))

    // 步进增减与上下限钳制
    cal.adjustOvertimeHours(by: WorkCalendar.overtimeStepHours, on: day)
    #expect(cal.overtimeHours(on: day) == 1.5)
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-25", "19:00"))

    cal.adjustOvertimeHours(by: -WorkCalendar.overtimeStepHours, on: day)
    #expect(cal.overtimeHours(on: day) == 1)
    cal.adjustOvertimeHours(by: -2, on: day)
    #expect(cal.overtimeHours(on: day) == 0)

    cal.setOvertimeHours(WorkCalendar.maxOvertimeHours, on: day)
    cal.adjustOvertimeHours(by: WorkCalendar.overtimeStepHours, on: day)
    #expect(cal.overtimeHours(on: day) == WorkCalendar.maxOvertimeHours)
}

@MainActor @Test func workProgressComputesRatioAcrossWorkday() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ironbowl-progress-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.startKey] = "08:30"
    settings[WorkCalendar.endKey] = "17:30"
    settings[WorkCalendar.flexMinutesKey] = 30
    let cal = WorkCalendar(database: db, settings: settings)

    // 上班前为 0，工作时段中点（13:00）为 0.5，下班后为 1
    #expect(cal.workProgress(on: time("2026-11-25", "08:00")) == 0)
    let midpoint = cal.workProgress(on: time("2026-11-25", "13:00"))
    #expect(midpoint != nil && abs((midpoint ?? 0) - 0.5) < 0.001)
    #expect(cal.workProgress(on: time("2026-11-25", "18:00")) == 1)

    // 设置当日加班 3h 后，实际下班顺延至 20:30（总跨度 12h），14:30 为 0.5、17:30 为 0.75
    let day = time("2026-11-25", "12:00")
    cal.setOvertimeHours(3, on: day)
    let otMid = cal.workProgress(on: time("2026-11-25", "14:30"))
    #expect(otMid != nil && abs((otMid ?? 0) - 0.5) < 0.001)
    let otThreeQuarter = cal.workProgress(on: time("2026-11-25", "17:30"))
    #expect(otThreeQuarter != nil && abs((otThreeQuarter ?? 0) - 0.75) < 0.001)
}

@MainActor @Test func coreV4MigratesZentaoDailyOvertime() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ironbowl-v4-migrate-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }

    // 模拟已跑过 core.v1~core.v3 与旧版 zentao.v3（存在 zentaoDailyOvertime 表）的数据库
    let oldPool = try DatabasePool(path: url.path)
    var oldMigrator = DatabaseMigrator()
    for m in AppDatabase.coreMigrations.filter({ $0.identifier != "core.v4" }) {
        oldMigrator.registerMigration(m.identifier, migrate: m.migrate)
    }
    oldMigrator.registerMigration("zentao.v3") { db in
        try db.create(table: "zentaoDailyOvertime") { t in
            t.primaryKey("date", .text)
            t.column("hours", .double).notNull()
            t.column("updatedAt", .datetime).notNull()
        }
    }
    try oldMigrator.migrate(oldPool)
    try oldPool.write { db in
        try db.execute(
            sql: "INSERT INTO zentaoDailyOvertime(date, hours, updatedAt) VALUES (?, ?, ?)",
            arguments: ["2026-11-25", 2.5, Date()]
        )
    }

    // 用 AppDatabase 打开，自动执行 core.v4 迁移
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.endKey] = "18:00"
    let cal = WorkCalendar(database: db, settings: settings)
    let day = time("2026-11-25", "12:00")
    #expect(cal.overtimeHours(on: day) == 2.5)
    #expect(cal.effectiveWorkEnd(on: day) == time("2026-11-25", "20:30"))
}

@MainActor @Test func parsesDayAttendanceStayHoursAnomaliesAndClockOutCallback() async throws {
    let dayStr = "2026-11-25"
    let onMs = Int64(time(dayStr, "08:50").timeIntervalSince1970 * 1000)
    let offEarlyMs = Int64(time(dayStr, "18:05").timeIntervalSince1970 * 1000)
    let offLateMs = Int64(time(dayStr, "19:20").timeIntervalSince1970 * 1000)
    let json = """
    {"ok":true,"data":{"records":[
      {"workDate":\(onMs),"checkType":"OnDuty","timeResult":"Normal","userCheckTime":\(onMs)},
      {"workDate":\(onMs),"checkType":"OffDuty","timeResult":"Normal","userCheckTime":\(offEarlyMs)},
      {"workDate":\(onMs),"checkType":"OffDuty","timeResult":"Normal","userCheckTime":\(offLateMs)}
    ]}}
    """
    let parsed = try DingTalkAttendance.parseDayAttendance(json, defaultDay: dayStr)
    #expect(parsed[dayStr]?.clockIn == time(dayStr, "08:50"))
    #expect(parsed[dayStr]?.clockOut == time(dayStr, "19:20"))
    #expect(parsed[dayStr]?.onDutyResult == "Normal")
    #expect(parsed[dayStr]?.offDutyResult == "Normal")

    let dws = try fakeDws(auth: #"{"authenticated":true,"user_id":"u1"}"#, attendance: json)
    let (cal, dbURL) = try makeCalendar(dws: dws)
    defer { try? FileManager.default.removeItem(at: dws); try? FileManager.default.removeItem(at: dbURL) }

    var syncedClockOut: Date?
    cal.onClockOutSynced = { _, out in
        syncedClockOut = out
    }

    let day = time(dayStr, "12:00")
    await cal.syncAttendance(for: day)
    #expect(cal.clockIn(on: day) == time(dayStr, "08:50"))
    #expect(cal.clockOut(on: day) == time(dayStr, "19:20"))
    #expect(syncedClockOut == time(dayStr, "19:20"))
    #expect(cal.scheduleText(on: day) == "打卡 08:50–19:20（已下班打卡）")

    // 08:50 到 19:20 共 10.5 小时，扣除默认午休 60 分钟 = 9.5 小时
    let stay = cal.actualStayHours(on: day)
    #expect(stay != nil && abs((stay ?? 0) - 9.5) < 0.01)
    #expect(cal.attendanceAnomalies(on: day, now: time("2026-11-26", "10:00")).isEmpty)

    // 迟到与缺下班卡判定（过去工作日缺卡才报，今天下班前不误报缺下班卡）
    let pastDay = time("2026-11-24", "12:00")
    cal.saveAttendance(AttendanceRecord(
        date: "2026-11-24",
        clockIn: time("2026-11-24", "09:20"),
        clockOut: nil,
        onDutyResult: "Late",
        offDutyResult: "NotSigned"
    ))
    let pastAnomalies = cal.attendanceAnomalies(on: pastDay, now: time("2026-11-25", "10:00"))
    #expect(pastAnomalies == [.late, .missingClockOut])

    // 当天尚未到下班时间，不误报缺下班卡
    let sameDayMorningAnomalies = cal.attendanceAnomalies(on: pastDay, now: time("2026-11-24", "11:00"))
    #expect(sameDayMorningAnomalies == [.late])
}

@MainActor @Test func offDayOvertimeUsesClockInOrDefaultStartAndOptionalLunch() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ironbowl-offday-ot-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try AppDatabase(url: url, migrations: [])
    let settings = SettingsStore(database: db)
    settings[WorkCalendar.weekdaysKey] = [2, 3, 4, 5, 6]
    settings[WorkCalendar.startKey] = "09:00"
    settings[WorkCalendar.endKey] = "18:00"
    settings[WorkCalendar.lunchMinutesKey] = 60
    settings[WorkCalendar.flexMinutesKey] = 30
    let cal = WorkCalendar(database: db, settings: settings)

    // 2026-11-28 是周六（非工作日）
    let saturday = time("2026-11-28", "12:00")
    #expect(!cal.isWorkday(saturday))
    #expect(!cal.hasActiveWorkSchedule(on: saturday))
    #expect(cal.effectiveWorkEnd(on: saturday) == nil)
    #expect(cal.workProgress(on: saturday) == nil)
    #expect(cal.scheduleText(on: saturday) == "今天休息")

    // 周六无打卡 + 加班 4h：以默认上班时间 09:00 为起点，<= 4h 不计午休 -> 13:00
    cal.setOvertimeHours(4, on: saturday)
    #expect(cal.hasActiveWorkSchedule(on: saturday))
    #expect(cal.isOffDayOvertime(on: saturday))
    #expect(cal.workStart(on: saturday) == time("2026-11-28", "09:00"))
    #expect(cal.effectiveWorkEnd(on: saturday) == time("2026-11-28", "13:00"))

    // 周六有钉钉打卡 09:44 + 加班 4h -> 13:44
    cal.setClockIn(time("2026-11-28", "09:44", second: 25), on: saturday)
    #expect(cal.workStart(on: saturday) == time("2026-11-28", "09:44"))
    #expect(cal.effectiveWorkEnd(on: saturday) == time("2026-11-28", "13:44"))
    #expect(cal.scheduleText(on: saturday) == "打卡 09:44 · 13:44 下班（加班 4h）")
    let halfProgress = cal.workProgress(on: time("2026-11-28", "11:44"))
    #expect(halfProgress != nil && abs((halfProgress ?? 0) - 0.5) < 0.001)

    // 周六打卡 09:44 + 加班 8h（开启午休 60 分钟）-> 18:44
    cal.setOvertimeHours(8, on: saturday)
    #expect(cal.offDayOvertimeLunchMinutes(on: saturday) == 60)
    #expect(cal.effectiveWorkEnd(on: saturday) == time("2026-11-28", "18:44"))

    // 关闭休息日计入午休 -> 17:44
    cal.setOffDayOvertimeIncludeLunch(false)
    #expect(cal.offDayOvertimeLunchMinutes(on: saturday) == 0)
    #expect(cal.effectiveWorkEnd(on: saturday) == time("2026-11-28", "17:44"))

    // 下午打卡 14:00 + 加班 5h -> 即使开启午休也不计午休 -> 19:00
    cal.setOffDayOvertimeIncludeLunch(true)
    cal.setClockIn(time("2026-11-28", "14:00"), on: saturday)
    cal.setOvertimeHours(5, on: saturday)
    #expect(cal.offDayOvertimeLunchMinutes(on: saturday) == 0)
    #expect(cal.effectiveWorkEnd(on: saturday) == time("2026-11-28", "19:00"))

    // 清除加班后保留打卡记录但不推算下班时间
    cal.setOvertimeHours(0, on: saturday)
    #expect(!cal.hasActiveWorkSchedule(on: saturday))
    #expect(cal.effectiveWorkEnd(on: saturday) == nil)
    #expect(cal.scheduleText(on: saturday) == "打卡 14:00（休息日，未设置加班时长）")
}

@MainActor @Test func syncAttendanceIfNeededWorksOnWeekendAndRespectsNotificationPolicy() async throws {
    let satStr = "2026-11-28"
    let onMs = Int64(time(satStr, "09:44").timeIntervalSince1970 * 1000)
    let okDws = try fakeDws(
        auth: #"{"authenticated":true,"user_id":"u1"}"#,
        attendance: #"{"ok":true,"data":{"records":[{"workDate":\#(onMs),"checkType":"OnDuty","timeResult":"Normal","userCheckTime":\#(onMs)}]}}"#
    )
    let (cal, dbURL) = try makeCalendar(dws: okDws)
    defer { try? FileManager.default.removeItem(at: okDws); try? FileManager.default.removeItem(at: dbURL) }

    let settings = SettingsStore(database: try AppDatabase(url: dbURL, migrations: []))
    settings[WorkCalendar.dingtalkEnabledKey] = true
    let satCalendar = WorkCalendar(database: try AppDatabase(url: dbURL, migrations: []), settings: settings)

    // 1. 周六未设置加班时，白天自动同步可读取到打卡
    let satMorning = time(satStr, "10:15")
    await satCalendar.syncAttendanceIfNeeded(now: satMorning)
    #expect(satCalendar.clockIn(on: satMorning) == time(satStr, "09:44"))
    _ = cal

    // 2. 周六未设置加班遇到需用户处理的错误时，不弹 onAttendanceIssue 打扰；设置加班后则触发回调
    let authFailDws = try fakeDws(auth: #"{"success":true,"authenticated":false}"#)
    defer { try? FileManager.default.removeItem(at: authFailDws) }
    let url2 = FileManager.default.temporaryDirectory.appending(path: "ironbowl-weekend-issue-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url2) }
    let db2 = try AppDatabase(url: url2, migrations: [])
    let settings2 = SettingsStore(database: db2)
    settings2[WorkCalendar.dingtalkEnabledKey] = true
    settings2[WorkCalendar.dingtalkPathKey] = authFailDws.path
    let cal2 = WorkCalendar(database: db2, settings: settings2)
    var issueCount = 0
    cal2.onAttendanceIssue = { _ in issueCount += 1 }

    await cal2.syncAttendanceIfNeeded(now: time(satStr, "10:15"))
    #expect(cal2.attendanceIssue == .notLoggedIn)
    #expect(issueCount == 0)

    cal2.setOvertimeHours(4, on: satMorning)
    await cal2.syncAttendanceIfNeeded(now: time(satStr, "12:00"))
    #expect(issueCount == 1)
}

@Test func parsesUntypedAttendanceRecordsAndCustomOvertimeInput() throws {
    let dayStr = "2026-11-28"
    let t1 = Int64(time(dayStr, "09:40").timeIntervalSince1970 * 1000)
    let t2 = Int64(time(dayStr, "18:20").timeIntervalSince1970 * 1000)
    let json = """
    {"ok":true,"data":{"records":[
      {"workDate":\(t1),"checkType":"","timeResult":"Normal","userCheckTime":\(t1)},
      {"workDate":\(t1),"timeResult":"Normal","userCheckTime":\(t2)}
    ]}}
    """
    let parsed = try DingTalkAttendance.parseDayAttendance(json, defaultDay: dayStr)
    #expect(parsed[dayStr]?.clockIn == time(dayStr, "09:40"))
    #expect(parsed[dayStr]?.clockOut == time(dayStr, "18:20"))

    #expect(DSOvertimeEditorView.parseCustomHours("6") == 6)
    #expect(DSOvertimeEditorView.parseCustomHours("4.5") == 4.5)
    #expect(DSOvertimeEditorView.parseCustomHours("3.5h") == 3.5)
    #expect(DSOvertimeEditorView.parseCustomHours("5小时") == 5)
    #expect(DSOvertimeEditorView.parseCustomHours("0") == 0)
    #expect(DSOvertimeEditorView.parseCustomHours("15") == WorkCalendar.maxOvertimeHours)
    #expect(DSOvertimeEditorView.parseCustomHours("-2") == nil)
    #expect(DSOvertimeEditorView.parseCustomHours("abc") == nil)
}
