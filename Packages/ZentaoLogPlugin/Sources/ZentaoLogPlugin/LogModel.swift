import Foundation
import IronBowlKit
import Observation

public nonisolated enum AutoLogDraftStrategy: String, Codable, Sendable, CaseIterable {
    case regenerate
    case submitExisting
    case skip
}

enum LogViewMode: String, CaseIterable, Hashable {
    case daily
    case calendar

    var title: String {
        switch self {
        case .daily: "手账"
        case .calendar: "月历"
        }
    }
}

public nonisolated struct AutoSubmitLogOptions: Sendable {
    public var draftStrategy: AutoLogDraftStrategy
    public var allowFallbackOnAIFailure: Bool
    public var requireMappedTask: Bool

    public init(
        draftStrategy: AutoLogDraftStrategy = .regenerate,
        allowFallbackOnAIFailure: Bool = true,
        requireMappedTask: Bool = false
    ) {
        self.draftStrategy = draftStrategy
        self.allowFallbackOnAIFailure = allowFallbackOnAIFailure
        self.requireMappedTask = requireMappedTask
    }
}

/// 日志插件的运行状态（界面和菜单栏共用）。
@Observable
final class LogModel {
    let context: PluginContext
    let store: LogStore
    var settings: SettingsStore { context.settings }

    // 当前日期与数据
    var date: Date = Calendar.current.startOfDay(for: Date())
    var activities: [RepoActivity] = []
    var repoStatuses: [RepoWorkspaceStatus] = []
    var dirtyRepoStatuses: [RepoWorkspaceStatus] { repoStatuses.filter(\.needsAttention) }
    var tasks: [ZentaoTask] = []
    var bugs: [ZentaoBug] = []
    var openBugs: [ZentaoBug] { bugs.filter(\.isOpen) }
    var drafts: [DraftEntry] = [] {
        didSet {
            if !isSwitchingDate {
                syncCurrentPendingFromDrafts()
            }
        }
    }
    var providerKind: AIProviderKind

    // 状态
    var viewMode: LogViewMode = .daily
    var calendarMonth: Date = EffortCalendarLayout.monthStart(for: Date())
    var selectedCalendarDate: Date = Calendar.current.startOfDay(for: Date())
    var isScanning = false
    var isLoadingTasks = false
    var isLoadingRecorded = false
    var isLoadingMonth = false
    var isGenerating = false
    var isSubmitting = false
    var updatingRecordedIDs: Set<UUID> = []
    var hasSyncedRemoteRecorded = false
    var message: String?
    var errorMessage: String?
    var monthErrorMessage: String?
    var lastScan: Date?
    var showAssignedSheet = false
    /// 今天已经提交过（本地记录或禅道已记录）。
    var todaySubmitted = false
    var todayCommitCount: Int?
    /// 最近 7 天及按月加载的已写日志（key = yyyy-MM-dd）。
    private(set) var recordedByDate: [String: [DraftEntry]] = [:]
    /// 已从禅道远端同步过的月份 key（yyyy-MM）。
    private(set) var syncedMonthKeys: Set<String> = []
    /// 按日期缓存与落盘的未提交草稿（key = yyyy-MM-dd）。
    private(set) var pendingByDate: [String: [DraftEntry]] = [:]
    @ObservationIgnored private var isSwitchingDate = false
    @ObservationIgnored private var extraTasks: [Int: ZentaoTask] = [:]
    @ObservationIgnored private var monthLoadGeneration = 0

    @ObservationIgnored private var client: ZentaoClient?
    @ObservationIgnored private var clientKey = ""
    @ObservationIgnored nonisolated(unsafe) private var externalDraftObserver: NSObjectProtocol?

    init(context: PluginContext) {
        self.context = context
        store = LogStore(db: context.database)
        providerKind = context.providers.defaultKind
        mappings = store.mappings()
        reloadLocalRecorded()
        reloadLocalPending()
        loadDraftsForCurrentDate()
        refreshTodaySubmitted()
        externalDraftObserver = NotificationCenter.default.addObserver(
            forName: ZentaoLogPlugin.externalDraftAddedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reloadLocalPending()
                self.loadDraftsForCurrentDate()
            }
        }
    }

    deinit {
        if let externalDraftObserver {
            NotificationCenter.default.removeObserver(externalDraftObserver)
        }
    }

    var dateString: String { WorkCalendar.dayString(date) }
    var isConfigured: Bool { !settings[LogKeys.account].isEmpty && !settings[LogKeys.password].isEmpty }
    var openTasks: [ZentaoTask] { tasks.filter(\.isOpen) }
    /// 仓库 → 禅道项目。缓存在内存里，界面才能观察到变化；写入时同步落库。
    private(set) var mappings: [String: RepoMapping] = [:]
    var recordedDrafts: [DraftEntry] { drafts.filter(\.isRecorded) }
    var pendingDrafts: [DraftEntry] { drafts.filter { !$0.isRecorded } }
    var recordedHours: Double { recordedDrafts.reduce(0) { $0 + $1.hours } }
    var totalHours: Double { drafts.reduce(0) { $0 + $1.hours } }
    var defaultHours: Double { context.workCalendar.defaultWorkHours }

    func baseWorkHours(on day: Date) -> Double {
        context.workCalendar.isWorkday(day) ? defaultHours : 0
    }

    func overtimeHours(on day: Date) -> Double {
        context.workCalendar.overtimeHours(on: day)
    }

    func targetHours(on day: Date) -> Double {
        baseWorkHours(on: day) + overtimeHours(on: day)
    }

    func remainingTargetHours(on day: Date) -> Double {
        max(0, targetHours(on: day) - recordedHours(on: day))
    }

    var baseWorkHours: Double { baseWorkHours(on: date) }

    var plannedOvertimeHours: Double {
        get { overtimeHours(on: date) }
        set { setOvertimeHours(newValue, for: date) }
    }

    var targetHours: Double { targetHours(on: date) }
    var remainingTargetHours: Double { remainingTargetHours(on: date) }

    func setOvertimeHours(_ hours: Double, for day: Date) {
        context.workCalendar.setOvertimeHours(hours, on: day)
    }

    func toggleOvertimeHours(_ hours: Double) {
        if abs(plannedOvertimeHours - hours) < 0.01 {
            plannedOvertimeHours = 0
        } else {
            plannedOvertimeHours = hours
        }
    }

    func task(_ id: Int?) -> ZentaoTask? {
        guard let id else { return nil }
        return tasks.first { $0.id == id } ?? extraTasks[id]
    }

    func recordedEntries(on day: Date) -> [DraftEntry] {
        recordedByDate[WorkCalendar.dayString(day)] ?? []
    }

    func recordedHours(on day: Date) -> Double {
        recordedEntries(on: day).reduce(0) { $0 + $1.hours }
    }

    func pendingEntries(on day: Date) -> [DraftEntry] {
        pendingByDate[WorkCalendar.dayString(day)] ?? []
    }

    func pendingHours(on day: Date) -> Double {
        pendingEntries(on: day).reduce(0) { $0 + $1.hours }
    }

    func pendingEntries(forDateString ds: String) -> [DraftEntry] {
        pendingByDate[ds] ?? []
    }

    func recordedEntries(forDateString ds: String) -> [DraftEntry] {
        recordedByDate[ds] ?? []
    }

    func updatePendingDraft(_ entry: DraftEntry, forDateString ds: String) {
        var list = pendingByDate[ds] ?? []
        guard let idx = list.firstIndex(where: { $0.id == entry.id }) else { return }
        let previous = list[idx]
        guard entry != previous else { return }
        list[idx] = entry
        list[idx].allowsRegeneration = false
        if entry.left != previous.left {
            list[idx].manualLeft = entry.left
        } else if entry.taskID != previous.taskID {
            list[idx].manualLeft = nil
        }
        DraftGenerator.recomputeLefts(&list, tasks: tasks, fallbackTaskID: settings[LogKeys.fallbackTaskID])
        setPending(list, for: ds)
        if dateString == ds {
            loadDraftsForCurrentDate()
        }
    }

    func addManualPending(forDateString ds: String) {
        var list = pendingByDate[ds] ?? []
        list.append(DraftEntry(taskID: settings[LogKeys.fallbackTaskID], hours: 1, left: 0, work: "", isManual: true))
        DraftGenerator.recomputeLefts(&list, tasks: tasks, fallbackTaskID: settings[LogKeys.fallbackTaskID])
        setPending(list, for: ds)
        if dateString == ds {
            loadDraftsForCurrentDate()
        }
    }

    func removePendingDraft(id: UUID, forDateString ds: String) {
        var list = (pendingByDate[ds] ?? []).filter { $0.id != id }
        DraftGenerator.recomputeLefts(&list, tasks: tasks, fallbackTaskID: settings[LogKeys.fallbackTaskID])
        setPending(list, for: ds)
        if dateString == ds {
            loadDraftsForCurrentDate()
        }
    }

    func submitPending(forDateString ds: String) async -> (succeeded: Int, failures: [String]) {
        guard !isGenerating && !isSubmitting else { return (0, ["正在生成或提交，请稍候"]) }
        isSubmitting = true
        defer { isSubmitting = false }
        errorMessage = nil
        let toSubmit = pendingByDate[ds] ?? []
        let result = await submitEntries(toSubmit, for: ds)
        if result.failures.isEmpty {
            message = "已提交 \(result.succeeded.count) 条日志到禅道"
        } else {
            errorMessage = (["成功 \(result.succeeded.count) 条，以下失败："] + result.failures).joined(separator: "\n")
        }
        await loadTasks()
        return (result.succeeded.count, result.failures)
    }

    func generateForDate(_ targetDate: Date, forceScan: Bool = true) async {
        let normalized = Calendar.current.startOfDay(for: targetDate)
        if !Calendar.current.isDate(date, inSameDayAs: normalized) {
            await select(date: normalized)
        } else if forceScan {
            await scan()
        }
        if isConfigured {
            await loadTasks()
        }
        await generate()
    }

    /// 最近 7 天（含今天）。
    var recentDays: [Date] {
        let today = Calendar.current.startOfDay(for: Date())
        return (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: today) }
    }

    // MARK: 客户端

    func zentao() throws -> ZentaoClient {
        let key = [settings[LogKeys.baseURL], settings[LogKeys.account], settings[LogKeys.password]].joined(separator: "\u{1f}")
        if let client, key == clientKey { return client }
        let c = try ZentaoClient(baseURL: settings[LogKeys.baseURL], account: settings[LogKeys.account], password: settings[LogKeys.password])
        client = c
        clientKey = key
        return c
    }

    // MARK: 扫描与任务

    func authorEmail() async -> String {
        let saved = settings[LogKeys.authorEmail]
        if !saved.isEmpty { return saved }
        if let email = await GitScanner.globalEmail() {
            settings[LogKeys.authorEmail] = email
            return email
        }
        return ""
    }

    func repos() -> [String] {
        GitScanner.discoverRepos(root: settings[LogKeys.gitRoot], depth: settings[LogKeys.gitDepth])
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        let targetDate = date
        let activeRepos = activeReposList()
        async let actsTask = scanActivities(for: targetDate, repos: activeRepos)
        async let statusTask = GitScanner.workspaceStatus(repos: activeRepos)
        let (acts, statuses) = await (actsTask, statusTask)
        repoStatuses = statuses
        guard let acts else { return }
        if Calendar.current.isDate(date, inSameDayAs: targetDate) {
            activities = acts
            lastScan = Date()
        }
        if Calendar.current.isDateInToday(targetDate) {
            todayCommitCount = acts.reduce(0) { $0 + $1.commits.count }
        }
    }

    private func activeReposList() -> [String] {
        let excluded = Set(mappings.values.filter(\.excluded).map(\.repoPath))
        return repos().filter { !excluded.contains($0) }
    }

    private func scanActivities(for day: Date, repos: [String]? = nil) async -> [RepoActivity]? {
        let email = await authorEmail()
        guard !email.isEmpty else {
            errorMessage = "没有提交作者邮箱，请在设置里填写"
            return nil
        }
        let targetRepos = repos ?? activeReposList()
        return await GitScanner.activity(repos: targetRepos, authorEmail: email, day: day)
    }

    /// 只为菜单栏统计今天的提交数，并刷新本地工作区巡检状态。
    func scanTodayCount() async {
        let activeRepos = activeReposList()
        async let statusTask = GitScanner.workspaceStatus(repos: activeRepos)
        let email = await authorEmail()
        if !email.isEmpty {
            let acts = await GitScanner.activity(repos: activeRepos, authorEmail: email, day: Date())
            todayCommitCount = acts.reduce(0) { $0 + $1.commits.count }
        }
        repoStatuses = await statusTask
    }

    func loadTasks() async {
        guard isConfigured, !isLoadingTasks else { return }
        isLoadingTasks = true
        defer { isLoadingTasks = false }
        do {
            try await fetchTasksThrowing()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 供后台巡检静默拉取最新指派给我的任务与 Bug（失败由调用方处理，不污染日报页错误横幅）。
    func fetchAssignedSilently() async throws {
        try await fetchTasksThrowing()
    }

    private func fetchTasksThrowing() async throws {
        let z = try zentao()
        async let fetchedTasks = z.myTasks()
        async let fetchedBugs = (try? z.myBugs()) ?? []
        tasks = try await fetchedTasks
        bugs = await fetchedBugs
        if settings[LogKeys.fallbackTaskID] == nil,
           let misc = openTasks.first(where: { $0.name.contains("杂项") }) {
            settings[LogKeys.fallbackTaskID] = misc.id
        }
    }

    private func candidateEstimateTaskIDs(extraLocal: [Submission] = []) -> [Int] {
        let recent = openTasks.sorted { $0.id > $1.id }.prefix(30).map(\.id)
        let consumed = (tasks + Array(extraTasks.values)).filter { $0.consumed > 0 }.prefix(40).map(\.id)
        return Array(
            Set(recent)
                .union(consumed)
                .union(store.lastTasks().values)
                .union(settings[LogKeys.fallbackTaskID].map { [$0] } ?? [])
                .union(extraLocal.map(\.taskID))
        )
    }

    func refresh() async {
        errorMessage = nil
        async let a: Void = scan()
        async let b: Void = loadTasksAndRecorded()
        _ = await (a, b)
    }

    private func loadTasksAndRecorded() async {
        await loadTasks()
        await loadRecentRecorded()
    }

    func select(date newDate: Date) async {
        let normalized = Calendar.current.startOfDay(for: newDate)
        let sameDay = Calendar.current.isDate(normalized, inSameDayAs: date)
        syncCurrentPendingFromDrafts()
        date = normalized
        let ds = WorkCalendar.dayString(normalized)
        if recordedByDate[ds] == nil {
            let local = store.submissions(on: ds)
            if !local.isEmpty {
                recordedByDate[ds] = DraftGenerator.mergeRecorded(remote: [], local: local)
            }
        }
        if pendingByDate[ds] == nil {
            let localPending = store.pendingDrafts(from: ds, to: ds)[ds]
            if let localPending, !localPending.isEmpty {
                pendingByDate[ds] = localPending
            }
        }
        loadDraftsForCurrentDate()
        if !sameDay {
            message = nil
        }
        if isConfigured && !hasSyncedRemoteRecorded {
            async let s: Void = scan()
            async let r: Void = loadRecentRecorded()
            _ = await (s, r)
        } else if !sameDay || lastScan == nil {
            await scan()
        }
    }

    func reloadLocalRecorded() {
        guard let minDate = recentDays.last.map(WorkCalendar.dayString) else { return }
        let grouped = Dictionary(grouping: store.submissions(since: minDate), by: \.date)
        var map = recordedByDate
        for ds in recentDays.map(WorkCalendar.dayString) {
            if let list = grouped[ds], !list.isEmpty {
                map[ds] = DraftGenerator.mergeRecorded(remote: [], local: list)
            } else {
                map.removeValue(forKey: ds)
            }
        }
        recordedByDate = map
    }

    private func reloadLocalPending() {
        let today = Calendar.current.startOfDay(for: Date())
        guard let minDay = Calendar.current.date(byAdding: .day, value: -30, to: today) else { return }
        let recentPending = store.pendingDrafts(since: WorkCalendar.dayString(minDay))
        for (ds, list) in recentPending {
            pendingByDate[ds] = list
        }
    }

    @discardableResult
    private func setPending(_ entries: [DraftEntry], for dateKey: String) -> Bool {
        let pending = entries.filter { !$0.isRecorded }
        guard pending != pendingEntries(forDateString: dateKey) else { return true }
        guard store.savePendingDrafts(pending, for: dateKey) else {
            errorMessage = "草稿未能写入本机数据库，请重试。"
            return false
        }
        pendingByDate[dateKey] = pending.isEmpty ? nil : pending
        return true
    }

    private func syncCurrentPendingFromDrafts() {
        setPending(drafts, for: dateString)
    }

    private func loadDraftsForCurrentDate() {
        isSwitchingDate = true
        defer { isSwitchingDate = false }
        drafts = recordedEntries(on: date) + (pendingByDate[dateString] ?? [])
    }

    /// 一次性同步最近 7 天在禅道和本地的已写日志（保留其他历史月份缓存）。
    func loadRecentRecorded() async {
        guard isConfigured, !isLoadingRecorded else { return }
        isLoadingRecorded = true
        defer { isLoadingRecorded = false }

        if tasks.isEmpty { await loadTasks() }
        let finished = (try? await zentao().finishedTasks()) ?? []
        var extra: [Int: ZentaoTask] = [:]
        for t in finished { extra[t.id] = t }
        extraTasks = extra

        let dateStrings = recentDays.map(WorkCalendar.dayString)
        guard let minDate = dateStrings.last else { return }

        let localAll = store.submissions(since: minDate)
        let localByDate = Dictionary(grouping: localAll, by: \.date)

        let recentOpen = openTasks.sorted { $0.id > $1.id }.prefix(30).map(\.id)
        let consumedTasks = (tasks + finished).filter { $0.consumed > 0 }.prefix(40).map(\.id)
        let candidateIDs = Set(recentOpen)
            .union(consumedTasks)
            .union(store.lastTasks().values)
            .union(settings[LogKeys.fallbackTaskID].map { [$0] } ?? [])
            .union(localAll.map(\.taskID))

        do {
            let remoteByDate = try await zentao().myEstimates(since: minDate, taskIDs: Array(candidateIDs))
            var nextMap = recordedByDate
            for ds in dateStrings {
                let entries = DraftGenerator.mergeRecorded(remote: remoteByDate[ds] ?? [], local: localByDate[ds] ?? [])
                if entries.isEmpty {
                    nextMap.removeValue(forKey: ds)
                } else {
                    nextMap[ds] = entries
                }
            }
            recordedByDate = nextMap
            hasSyncedRemoteRecorded = true
            syncRecordedIntoDrafts()
            refreshTodaySubmitted()
        } catch {
            if errorMessage == nil { errorMessage = error.localizedDescription }
        }
    }

    // MARK: 月历视图

    /// 立即从本地数据库补充目标月份网格区间内的已提交记录与草稿（不覆盖已有远端缓存）。
    func loadLocalMonth(for monthDate: Date) {
        let cells = EffortCalendarLayout.gridCells(for: monthDate)
        guard let startDS = cells.first?.dateString, let endDS = cells.last?.dateString else { return }

        let localSubs = store.submissions(from: startDS, to: endDS)
        let grouped = Dictionary(grouping: localSubs, by: \.date)
        var nextRecorded = recordedByDate
        var recordedChanged = false
        for (ds, list) in grouped where nextRecorded[ds] == nil {
            let merged = DraftGenerator.mergeRecorded(remote: [], local: list)
            if !merged.isEmpty {
                nextRecorded[ds] = merged
                recordedChanged = true
            }
        }
        if recordedChanged {
            recordedByDate = nextRecorded
        }

        let monthPending = store.pendingDrafts(from: startDS, to: endDS)
        var nextPending = pendingByDate
        var pendingChanged = false
        for cell in cells {
            let ds = cell.dateString
            if let list = monthPending[ds], !list.isEmpty {
                if nextPending[ds] != list {
                    nextPending[ds] = list
                    pendingChanged = true
                }
            } else if nextPending[ds] != nil {
                nextPending.removeValue(forKey: ds)
                pendingChanged = true
            }
        }
        if pendingChanged {
            pendingByDate = nextPending
        }
    }

    /// 拉取并合并整月禅道日报记录（含网格首尾跨月日期）。
    func loadMonthRecorded(for monthDate: Date, force: Bool = false) async {
        let month = EffortCalendarLayout.monthStart(for: monthDate)
        let monthKey = EffortCalendarLayout.monthKey(for: month)
        loadLocalMonth(for: month)

        guard isConfigured else {
            monthErrorMessage = nil
            return
        }
        if !force && syncedMonthKeys.contains(monthKey) {
            return
        }

        monthLoadGeneration += 1
        let token = monthLoadGeneration
        isLoadingMonth = true
        monthErrorMessage = nil
        defer {
            if token == monthLoadGeneration {
                isLoadingMonth = false
            }
        }

        let cells = EffortCalendarLayout.gridCells(for: month)
        guard let startDS = cells.first?.dateString, let endDS = cells.last?.dateString else { return }

        if tasks.isEmpty {
            await loadTasks()
        }
        if extraTasks.isEmpty {
            let finished = (try? await zentao().finishedTasks()) ?? []
            var extra: [Int: ZentaoTask] = [:]
            for t in finished { extra[t.id] = t }
            extraTasks = extra
        }

        let localAll = store.submissions(from: startDS, to: endDS)
        let localByDate = Dictionary(grouping: localAll, by: \.date)
        let candidateIDs = candidateEstimateTaskIDs(extraLocal: localAll)

        do {
            let remoteByDate = try await zentao().myEstimates(since: startDS, taskIDs: candidateIDs, maxPages: 20)
            guard token == monthLoadGeneration else { return }

            var nextMap = recordedByDate
            for cell in cells {
                let ds = cell.dateString
                let entries = DraftGenerator.mergeRecorded(remote: remoteByDate[ds] ?? [], local: localByDate[ds] ?? [])
                if entries.isEmpty {
                    nextMap.removeValue(forKey: ds)
                } else {
                    nextMap[ds] = entries
                }
            }
            recordedByDate = nextMap
            syncedMonthKeys.insert(monthKey)

            if dateString >= startDS && dateString <= endDS {
                syncRecordedIntoDrafts()
            }
            refreshTodaySubmitted()
        } catch {
            guard token == monthLoadGeneration else { return }
            monthErrorMessage = error.localizedDescription
        }
    }

    func shiftCalendarMonth(by delta: Int) async {
        let next = EffortCalendarLayout.shiftMonth(calendarMonth, by: delta)
        calendarMonth = next
        let cal = EffortCalendarLayout.gregorianMondayCalendar
        let today = cal.startOfDay(for: Date())
        if EffortCalendarLayout.monthKey(for: next) == EffortCalendarLayout.monthKey(for: today) {
            selectedCalendarDate = today
        } else {
            selectedCalendarDate = next
        }
        await loadMonthRecorded(for: next)
    }

    func goCalendarToday() async {
        let cal = EffortCalendarLayout.gregorianMondayCalendar
        let today = cal.startOfDay(for: Date())
        calendarMonth = EffortCalendarLayout.monthStart(for: today)
        selectedCalendarDate = today
        await loadMonthRecorded(for: calendarMonth)
    }

    func openCalendarForCurrentDate() async {
        let cal = EffortCalendarLayout.gregorianMondayCalendar
        let target = cal.startOfDay(for: date)
        calendarMonth = EffortCalendarLayout.monthStart(for: target)
        selectedCalendarDate = target
        viewMode = .calendar
        await loadMonthRecorded(for: calendarMonth)
    }

    func jumpToDaily(date targetDate: Date) async {
        viewMode = .daily
        await select(date: targetDate)
    }

    func zentaoEffortCalendarWebURL() -> URL? {
        var base = settings[LogKeys.baseURL].trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty else { return nil }
        return URL(string: "\(base)/effort-calendar.html")
    }

    func entryTitle(_ entry: DraftEntry) -> String {
        if let t = task(entry.taskID) { return "#\(t.id) \(t.name)" }
        if let id = entry.taskID, let title = entry.taskTitle, !title.isEmpty { return "#\(id) \(title)" }
        if let title = entry.taskTitle, !title.isEmpty { return title }
        if let id = entry.taskID { return "#\(id)" }
        return "禅道日志"
    }

    func entryProjectAndTitle(_ entry: DraftEntry) -> String {
        if let t = task(entry.taskID) {
            return "\(t.projectName) · #\(t.id) \(t.name)"
        }
        return entryTitle(entry)
    }

    func suggestedLeft(forNewTaskID newTaskID: Int?, original: DraftEntry, hours: Double) -> Double {
        if newTaskID == original.taskID {
            return max(0, original.left)
        }
        if let t = task(newTaskID) {
            return max(0, t.left - hours)
        }
        return 0
    }

    func recordedTaskPickerOptions(for entry: DraftEntry) -> [DSPickerOption<Int?>] {
        var options: [DSPickerOption<Int?>] = []
        if let currentID = entry.taskID {
            if !openTasks.contains(where: { $0.id == currentID }) {
                if let t = task(currentID) {
                    options.append(DSPickerOption(
                        Int?.some(currentID),
                        title: "#\(t.id) \(t.name)",
                        subtitle: "\(t.projectName)（\(t.statusText)）",
                        triggerTitle: "\(t.projectName) · #\(t.id) \(t.name)"
                    ))
                } else {
                    let title = entry.taskTitle.flatMap { $0.isEmpty ? nil : $0 }
                    let label = title.map { "#\(currentID) \($0)" } ?? "#\(currentID)"
                    options.append(DSPickerOption(
                        Int?.some(currentID),
                        title: label,
                        subtitle: "当前记录任务",
                        triggerTitle: label
                    ))
                }
            }
        } else {
            let title = entry.taskTitle.flatMap { $0.isEmpty ? nil : $0 } ?? "当前非任务记录"
            options.append(DSPickerOption(
                nil,
                title: title,
                subtitle: "保持原关联对象不变",
                triggerTitle: title
            ))
        }

        options += projects.flatMap { p in
            openTasks.filter { $0.projectID == p.id }.map {
                DSPickerOption(
                    Int?.some($0.id),
                    title: "#\($0.id) \($0.name)",
                    subtitle: p.name,
                    triggerTitle: "\(p.name) · #\($0.id) \($0.name)"
                )
            }
        }
        return options
    }

    private func syncRecordedIntoDrafts() {
        syncCurrentPendingFromDrafts()
        loadDraftsForCurrentDate()
    }

    // MARK: 生成

    func generate() async {
        guard !isGenerating && !isSubmitting else { return }
        isGenerating = true
        defer { isGenerating = false }
        errorMessage = nil
        message = nil
        let targetDate = date
        let targetDateString = WorkCalendar.dayString(targetDate)
        let targetActivities: [RepoActivity]
        if !activities.isEmpty && lastScan != nil {
            targetActivities = activities
        } else {
            targetActivities = await scanActivities(for: targetDate) ?? []
            if dateString == targetDateString {
                activities = targetActivities
                lastScan = Date()
                if Calendar.current.isDateInToday(targetDate) {
                    todayCommitCount = targetActivities.reduce(0) { $0 + $1.commits.count }
                }
            }
        }
        if isConfigured { await loadTasks() }

        let maps = mappings
        var diffs: [String: String] = [:]
        for act in targetActivities where maps[act.repoPath]?.sendDiff == true {
            for c in act.commits { diffs[c.hash] = await GitScanner.diff(repo: act.repoPath, hash: c.hash) }
        }

        var recorded: [ZentaoEstimate] = []
        if isConfigured {
            // 拉取禅道当天已记工时：最近的 30 个未关闭任务 + 已消耗工时任务 + 上次用过的 + 兜底任务。
            let candidateIDs = candidateEstimateTaskIDs()
            recorded = (try? await zentao().myEstimates(on: targetDateString, taskIDs: candidateIDs)) ?? []
        }

        let info = context.workCalendar.dayInfo(targetDate)
        let localSubmissions = store.submissions(on: targetDateString)
        let plannedOT = overtimeHours(on: targetDate)
        let input = DraftInput(
            date: targetDateString,
            isWorkday: info.isWorkday,
            offDayOvertime: settings[LogKeys.offDayOvertime],
            defaultHours: defaultHours,
            activities: targetActivities,
            mappings: maps,
            openTasks: openTasks,
            lastTasks: store.lastTasks(),
            fallbackTaskID: settings[LogKeys.fallbackTaskID],
            recorded: recorded,
            diffs: diffs,
            promptTemplate: settings[LogKeys.prompt],
            overtimeHours: plannedOT,
            workEnd: context.workCalendar.workEnd(on: targetDate),
            localSubmissions: localSubmissions,
            pendingDrafts: pendingEntries(forDateString: targetDateString)
        )
        let provider = context.providers.config(providerKind)
        let output = await DraftGenerator.generate(input, provider: provider.executablePath.isEmpty ? nil : provider)
        guard pendingEntries(forDateString: targetDateString) == input.pendingDrafts else {
            message = "生成期间草稿有变动，已保留最新内容，请重新生成。"
            return
        }
        let mergedRecorded = DraftGenerator.mergeRecorded(remote: recorded, local: localSubmissions)
        let pendingOnly = output.entries.filter { !$0.isRecorded }
        guard setPending(pendingOnly, for: targetDateString) else { return }
        if mergedRecorded.isEmpty {
            recordedByDate.removeValue(forKey: targetDateString)
        } else {
            recordedByDate[targetDateString] = mergedRecorded
        }
        if dateString == targetDateString {
            loadDraftsForCurrentDate()
        }
        refreshTodaySubmitted()
        if let err = output.aiError {
            errorMessage = "AI 生成失败，已改用提交信息拼接：\(err)"
        } else if output.usedAI, let s = output.aiSeconds {
            message = "\(provider.kind.displayName) 生成完成，用时 \(Int(s)) 秒"
        } else if targetActivities.isEmpty {
            message = "这一天没有找到你的提交，可以手动添加工作内容"
        } else if pendingOnly.isEmpty {
            let recordedTotal = mergedRecorded.reduce(0) { $0 + $1.hours }
            let target = targetHours(on: targetDate)
            if !info.isWorkday && plannedOT <= 0 {
                message = "当天是休息日，默认需填 0 小时；如需生成加班日志，请先点击上方「加班」设置时长"
            } else if target > 0 && recordedTotal >= target {
                message = "当天已记录 \(hoursText(recordedTotal)) 小时，已达目标工时；如需继续补记加班，请调高加班时长"
            }
        }
    }

    // MARK: 编辑

    func addManual() {
        drafts.append(DraftEntry(taskID: settings[LogKeys.fallbackTaskID], hours: 1, left: 0, work: "", isManual: true))
        recomputeLefts()
    }

    /// 从左页 Git 提交小票摘录一条到待提交草稿。
    func addDraftFromCommit(activity: RepoActivity, commit: GitCommit) {
        let projectID = mappings[activity.repoPath]?.projectID
        let matchedTaskID = projectID.flatMap { pid in
            openTasks.first(where: { $0.projectID == pid })?.id
        }
        let lastTaskID = store.lastTasks()[activity.repoPath].flatMap { tid in
            openTasks.contains(where: { $0.id == tid }) ? tid : nil
        }
        let taskID = lastTaskID ?? matchedTaskID ?? settings[LogKeys.fallbackTaskID]
        let cleaned = DraftGenerator.cleanSubject(commit.subject)
        let workText = cleaned.isEmpty ? commit.subject : cleaned
        drafts.append(DraftEntry(
            taskID: taskID,
            hours: 1,
            left: 0,
            work: workText,
            repoPaths: [activity.repoPath],
            commitHashes: [commit.hash],
            isFallback: taskID == settings[LogKeys.fallbackTaskID],
            isManual: true
        ))
        recomputeLefts()
    }

    func addOvertime(hours: Double, taskID: Int?, work: String) {
        drafts.append(DraftEntry(taskID: taskID, hours: hours, left: 0, work: work.isEmpty ? "加班处理工作" : work,
                                 isFallback: taskID == settings[LogKeys.fallbackTaskID], isOvertime: true, isManual: true))
        recomputeLefts()
    }

    // MARK: 我的禅道速览操作

    func addDraftFromAssignedTask(_ task: ZentaoTask) {
        let fallback = settings[LogKeys.fallbackTaskID]
        drafts.append(DraftEntry(
            taskID: task.id,
            taskTitle: task.name,
            hours: 1,
            left: max(0, task.left - 1),
            work: "1. 推进「\(task.name)」相关工作",
            isFallback: task.id == fallback,
            isManual: true
        ))
        recomputeLefts()
        message = "已将任务 #\(task.id) 加入 \(dateString) 草稿"
    }

    func addDraftFromAssignedBug(_ bug: ZentaoBug) {
        let matchedTaskID = openTasks.first(where: { $0.projectID == bug.projectID && bug.projectID > 0 })?.id
            ?? settings[LogKeys.fallbackTaskID]
        drafts.append(DraftEntry(
            taskID: matchedTaskID,
            hours: 1,
            left: 0,
            work: "1. 修复问题 #\(bug.id)：\(bug.title)",
            isFallback: matchedTaskID == settings[LogKeys.fallbackTaskID],
            isManual: true
        ))
        recomputeLefts()
        message = "已将 Bug #\(bug.id) 加入 \(dateString) 草稿"
    }

    @discardableResult
    func addTodoFromTask(_ task: ZentaoTask) -> Bool {
        if context.todos.items.contains(where: { !$0.isCompleted && $0.zentaoObjectType == "task" && $0.zentaoObjectID == task.id }) {
            return false
        }
        let item = context.todos.add(
            title: "#\(task.id) \(task.name)",
            notes: task.projectName,
            dueDate: dateString,
            priority: .important,
            estimatedHours: max(0.5, min(8, task.left > 0 ? task.left : 1)),
            zentaoObjectType: "task",
            zentaoObjectID: task.id
        )
        return item != nil
    }

    @discardableResult
    func addTodoFromBug(_ bug: ZentaoBug) -> Bool {
        if context.todos.items.contains(where: { !$0.isCompleted && $0.zentaoObjectType == "bug" && $0.zentaoObjectID == bug.id }) {
            return false
        }
        let priority: TodoPriority = bug.severity <= 2 ? .urgent : .important
        let item = context.todos.add(
            title: "修复 Bug #\(bug.id)：\(bug.title)",
            notes: bug.productName,
            dueDate: dateString,
            priority: priority,
            estimatedHours: 1,
            zentaoObjectType: "bug",
            zentaoObjectID: bug.id
        )
        return item != nil
    }

    func zentaoItemWebURL(type: String, id: Int) -> URL? {
        var base = settings[LogKeys.baseURL].trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty else { return nil }
        return URL(string: "\(base)/\(type)-view-\(id).html")
    }

    func recomputeLefts() {
        DraftGenerator.recomputeLefts(&drafts, tasks: tasks, fallbackTaskID: settings[LogKeys.fallbackTaskID])
    }

    /// 当天剩余可分配工时最多的那条（加班默认记到这里）。
    var busiestTaskID: Int? {
        pendingDrafts.max { $0.hours < $1.hours }?.taskID ?? settings[LogKeys.fallbackTaskID]
    }

    // MARK: 提交

    func submit() async {
        guard !isGenerating && !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        errorMessage = nil
        let targetDateString = dateString
        let result = await submitEntries(pendingDrafts, for: targetDateString)
        if result.failures.isEmpty {
            message = "已提交 \(result.succeeded.count) 条日志到禅道"
        } else {
            errorMessage = (["成功 \(result.succeeded.count) 条，以下失败："] + result.failures).joined(separator: "\n")
        }
        await loadTasks()
    }

    private func submitEntries(_ toSubmit: [DraftEntry], for targetDateString: String) async -> (succeeded: [DraftEntry], failures: [String]) {
        var failures: [String] = []
        var submittedIDs = Set<UUID>()
        var newlyRecorded: [DraftEntry] = []
        for var d in toSubmit {
            guard let taskID = d.taskID, d.hours > 0, !d.work.trimmingCharacters(in: .whitespaces).isEmpty else {
                failures.append("有一条没选任务、工时为 0 或内容为空，已跳过")
                continue
            }
            do {
                let created = try await zentao().recordEstimate(taskID: taskID, date: targetDateString, consumed: d.hours, left: d.left, work: d.work)
                let localID = store.add(Submission(id: nil, date: targetDateString, taskID: taskID, hours: d.hours, left: d.left,
                                                   work: d.work, isOvertime: d.isOvertime, submittedAt: Date()))
                store.setLastTask(taskID, for: d.repoPaths)
                d.isRecorded = true
                d.remoteEstimateID = created?.id
                d.remoteObjectType = created?.objectType ?? "task"
                d.remoteObjectID = created?.objectID ?? taskID
                d.localSubmissionID = localID
                submittedIDs.insert(d.id)
                newlyRecorded.append(d)
            } catch {
                failures.append("#\(taskID)：\(error.localizedDescription)")
            }
        }
        if !submittedIDs.isEmpty {
            let remainingPending = (pendingByDate[targetDateString] ?? []).filter { !submittedIDs.contains($0.id) }
            setPending(remainingPending, for: targetDateString)
            recordedByDate[targetDateString, default: []].append(contentsOf: newlyRecorded)
            if dateString == targetDateString {
                loadDraftsForCurrentDate()
            }
        }
        refreshTodaySubmitted()
        return (newlyRecorded, failures)
    }

    // MARK: 修改与删除已入账日报

    private func resolveRemoteEstimate(for entry: DraftEntry, on ds: String) async throws -> ZentaoEstimate? {
        let candidates: [ZentaoEstimate]
        if let tid = entry.taskID, tid > 0 {
            candidates = try await zentao().estimates(taskID: tid)
        } else {
            candidates = try await zentao().myEstimates(on: ds, taskIDs: candidateEstimateTaskIDs())
        }
        let targetWork = DraftGenerator.normalizeWork(entry.work)
        return candidates.first { est in
            est.date == ds
                && abs(est.consumed - entry.hours) < 0.01
                && DraftGenerator.normalizeWork(est.work) == targetWork
                && (entry.taskID == nil || est.taskID == entry.taskID)
        }
    }

    private func resolveLocalSubmissionID(for entry: DraftEntry, on ds: String) -> Int64? {
        if let id = entry.localSubmissionID {
            return id
        }
        let targetWork = DraftGenerator.normalizeWork(entry.work)
        return store.submissions(on: ds).first { s in
            (entry.taskID == nil || s.taskID == entry.taskID)
                && abs(s.hours - entry.hours) < 0.01
                && DraftGenerator.normalizeWork(s.work) == targetWork
        }?.id
    }

    @discardableResult
    func updateRecordedEntry(
        _ original: DraftEntry,
        forDateString ds: String,
        taskID: Int?,
        hours: Double,
        left: Double,
        work: String,
        isOvertime: Bool
    ) async -> String? {
        guard !updatingRecordedIDs.contains(original.id) else { return "正在保存中，请稍候" }
        let isTaskChanged = (taskID != original.taskID)
        if isTaskChanged && taskID == nil {
            return "请选择目标项目与任务"
        }
        let trimmedWork = work.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWork.isEmpty else { return "工作内容不能为空" }
        guard hours.isFinite && hours > 0 else { return "消耗工时必须大于 0" }
        guard left.isFinite && left >= 0 else { return "剩余工时不能为负数" }

        updatingRecordedIDs.insert(original.id)
        defer { updatingRecordedIDs.remove(original.id) }
        errorMessage = nil
        message = nil

        var finalHours = hours
        var finalLeft = left
        var finalWork = trimmedWork
        var resolvedRemoteID = original.remoteEstimateID
        var resolvedObjectType = original.remoteObjectType ?? "task"
        var resolvedObjectID = original.remoteObjectID ?? original.taskID

        if isConfigured {
            do {
                if resolvedRemoteID == nil, let matched = try await resolveRemoteEstimate(for: original, on: ds) {
                    resolvedRemoteID = matched.id
                    resolvedObjectType = matched.objectType
                    resolvedObjectID = matched.objectID ?? (matched.taskID > 0 ? matched.taskID : resolvedObjectID)
                }

                if isTaskChanged, let newTaskID = taskID {
                    guard let oldEstimateID = resolvedRemoteID else {
                        let msg = "未在禅道找到原工时记录 ID，请先点右上角刷新同步后再修改项目"
                        errorMessage = msg
                        return msg
                    }
                    let created = try await zentao().recordEstimate(
                        taskID: newTaskID,
                        date: ds,
                        consumed: hours,
                        left: left,
                        work: trimmedWork
                    )
                    finalHours = created?.consumed ?? hours
                    finalLeft = created?.left ?? left
                    if let createdWork = created?.work.trimmingCharacters(in: .whitespacesAndNewlines),
                       !createdWork.isEmpty {
                        finalWork = createdWork
                    }
                    let newRemoteID = created?.id
                    let newObjectType = created?.objectType ?? "task"
                    let newObjectID = created?.objectID ?? newTaskID

                    do {
                        try await zentao().deleteEstimate(
                            estimateID: oldEstimateID,
                            taskID: original.taskID,
                            date: ds
                        )
                    } catch {
                        let insertedLocalID = store.add(Submission(
                            id: nil,
                            date: ds,
                            taskID: newTaskID,
                            hours: finalHours,
                            left: finalLeft,
                            work: finalWork,
                            isOvertime: isOvertime,
                            submittedAt: Date()
                        ))
                        let migratedEntry = DraftEntry(
                            taskID: newTaskID,
                            taskTitle: task(newTaskID)?.name,
                            hours: finalHours,
                            left: finalLeft,
                            work: finalWork,
                            isFallback: newTaskID == settings[LogKeys.fallbackTaskID],
                            isOvertime: isOvertime,
                            isRecorded: true,
                            remoteEstimateID: newRemoteID,
                            remoteObjectType: newObjectType,
                            remoteObjectID: newObjectID,
                            localSubmissionID: insertedLocalID
                        )
                        recordedByDate[ds, default: []].append(migratedEntry)
                        if dateString == ds {
                            loadDraftsForCurrentDate()
                        }
                        refreshTodaySubmitted()
                        await loadTasks()
                        let msg = "已在新任务 #\(newTaskID) 写入新日志，但删除原记录 #\(oldEstimateID) 失败：\(error.localizedDescription)，请手动删除原记录"
                        errorMessage = msg
                        return msg
                    }

                    resolvedRemoteID = newRemoteID
                    resolvedObjectType = newObjectType
                    resolvedObjectID = newObjectID
                } else {
                    guard let estimateID = resolvedRemoteID else {
                        let msg = "未在禅道找到该条工时记录 ID，请先点右上角刷新同步后再修改"
                        errorMessage = msg
                        return msg
                    }
                    let verified = try await zentao().updateEstimate(
                        estimateID: estimateID,
                        taskID: original.taskID,
                        objectType: resolvedObjectType,
                        objectID: resolvedObjectID,
                        date: ds,
                        consumed: hours,
                        left: left,
                        work: trimmedWork
                    )
                    finalHours = verified.consumed
                    finalLeft = verified.left
                    let verifiedWork = verified.work.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !verifiedWork.isEmpty {
                        finalWork = verifiedWork
                    }
                }
            } catch {
                let msg = error.localizedDescription
                errorMessage = msg
                return msg
            }
        }

        let resolvedTaskID = taskID ?? original.taskID
        var resolvedLocalID = resolveLocalSubmissionID(for: original, on: ds)
        if let localID = resolvedLocalID {
            if let subTaskID = resolvedTaskID {
                store.updateSubmission(
                    id: localID,
                    taskID: subTaskID,
                    hours: finalHours,
                    left: finalLeft,
                    work: finalWork,
                    isOvertime: isOvertime
                )
            }
        } else if (isOvertime || isTaskChanged), let subTaskID = resolvedTaskID {
            resolvedLocalID = store.add(Submission(
                id: nil,
                date: ds,
                taskID: subTaskID,
                hours: finalHours,
                left: finalLeft,
                work: finalWork,
                isOvertime: isOvertime,
                submittedAt: Date()
            ))
        }

        if original.work != finalWork,
           JournalHighlight.isHighlighted(date: ds, work: original.work, in: settings) {
            JournalHighlight.toggle(date: ds, work: original.work, in: settings)
            if !JournalHighlight.isHighlighted(date: ds, work: finalWork, in: settings) {
                JournalHighlight.toggle(date: ds, work: finalWork, in: settings)
            }
        }

        if var list = recordedByDate[ds], let idx = list.firstIndex(where: { $0.id == original.id }) {
            list[idx].taskID = taskID
            list[idx].taskTitle = task(taskID)?.name ?? (isTaskChanged ? nil : original.taskTitle)
            list[idx].isFallback = (taskID != nil && taskID == settings[LogKeys.fallbackTaskID])
            list[idx].hours = finalHours
            list[idx].left = finalLeft
            list[idx].work = finalWork
            list[idx].isOvertime = isOvertime
            list[idx].remoteEstimateID = resolvedRemoteID
            list[idx].remoteObjectType = resolvedObjectType
            list[idx].remoteObjectID = resolvedObjectID
            list[idx].localSubmissionID = resolvedLocalID
            recordedByDate[ds] = list
        }
        if dateString == ds {
            loadDraftsForCurrentDate()
        }
        refreshTodaySubmitted()
        if isConfigured {
            await loadTasks()
        }
        if isTaskChanged {
            message = isConfigured ? "已更新项目与任务并同步禅道" : "已更新本地日报项目与内容"
        } else if isConfigured && abs(finalLeft - left) > 0.01 {
            message = "已更新禅道日报记录（禅道保持剩余工时 \(hoursText(finalLeft))h）"
        } else {
            message = isConfigured ? "已更新禅道日报记录" : "已更新本地日报记录"
        }
        return nil
    }

    @discardableResult
    func deleteRecordedEntry(_ original: DraftEntry, forDateString ds: String) async -> String? {
        guard !updatingRecordedIDs.contains(original.id) else { return "正在处理中，请稍候" }
        updatingRecordedIDs.insert(original.id)
        defer { updatingRecordedIDs.remove(original.id) }
        errorMessage = nil
        message = nil

        var resolvedRemoteID = original.remoteEstimateID
        if isConfigured {
            do {
                if resolvedRemoteID == nil, let matched = try await resolveRemoteEstimate(for: original, on: ds) {
                    resolvedRemoteID = matched.id
                }
                guard let estimateID = resolvedRemoteID else {
                    let msg = "未在禅道找到该条工时记录 ID，请先点右上角刷新同步后再删除"
                    errorMessage = msg
                    return msg
                }
                try await zentao().deleteEstimate(estimateID: estimateID, taskID: original.taskID, date: ds)
            } catch {
                let msg = error.localizedDescription
                errorMessage = msg
                return msg
            }
        }

        if let localID = resolveLocalSubmissionID(for: original, on: ds) {
            store.deleteSubmission(id: localID)
        }
        if var list = recordedByDate[ds] {
            list.removeAll { $0.id == original.id }
            if list.isEmpty {
                recordedByDate.removeValue(forKey: ds)
            } else {
                recordedByDate[ds] = list
            }
        }
        if dateString == ds {
            loadDraftsForCurrentDate()
        }
        refreshTodaySubmitted()
        if isConfigured {
            await loadTasks()
        }
        message = isConfigured ? "已删除该条禅道日报记录" : "已删除该条本地日报记录"
        return nil
    }

    /// 供定时任务调用：检查今日是否已提交，未提交则扫描、生成并自动提交到禅道（不影响用户正在浏览的日期）。
    func autoGenerateAndSubmitToday(options: AutoSubmitLogOptions = AutoSubmitLogOptions(), now: Date = Date()) async -> ScheduledTaskOutcome {
        guard isConfigured else {
            return .failed(
                summary: "未配置禅道账号，无法自动提交",
                detail: "请先在「设置 → 禅道日志 → 禅道账号」填写禅道地址、账号和密码。",
                actionTitle: "去填写账号",
                actionSettingsPageID: ZentaoLogPlugin.settingsAccountID
            )
        }
        guard !isGenerating && !isSubmitting else {
            return .skipped(
                summary: "当前正在生成或提交日志，跳过本次自动执行",
                detail: "请等待当前手动生成或提交操作完成后再试。"
            )
        }

        isGenerating = true
        defer { isGenerating = false }

        let targetDate = Calendar.current.startOfDay(for: now)
        let todayString = WorkCalendar.dayString(targetDate)
        let localSubmissions = store.submissions(on: todayString)

        let remoteRecorded: [ZentaoEstimate]
        do {
            try await fetchTasksThrowing()
            let candidateIDs = candidateEstimateTaskIDs(extraLocal: localSubmissions)
            remoteRecorded = try await zentao().myEstimates(on: todayString, taskIDs: candidateIDs)
        } catch {
            return .failed(
                summary: "同步禅道今日工时失败，为避免重复提交已中止",
                detail: error.localizedDescription,
                actionTitle: "查看日志",
                actionPluginID: ZentaoLogPlugin.pluginID
            )
        }

        let mergedRecorded = DraftGenerator.mergeRecorded(remote: remoteRecorded, local: localSubmissions)
        if mergedRecorded.isEmpty {
            recordedByDate.removeValue(forKey: todayString)
        } else {
            recordedByDate[todayString] = mergedRecorded
        }
        if dateString == todayString {
            loadDraftsForCurrentDate()
        }
        refreshTodaySubmitted()

        if !mergedRecorded.isEmpty {
            let totalRecorded = mergedRecorded.reduce(0) { $0 + $1.hours }
            let lines = mergedRecorded.map { entry in
                let title = entry.taskTitle ?? task(entry.taskID).map { "#\($0.id) \($0.name)" } ?? (entry.taskID.map { "#\($0)" } ?? "未关联任务")
                return "- \(title)（\(hoursText(entry.hours))h）：\(entry.work.replacingOccurrences(of: "\n", with: " "))"
            }.joined(separator: "\n")
            return .skipped(
                summary: "今日已提交日志（共 \(hoursText(totalRecorded))h），跳过自动提交",
                detail: "检测到今日已有 \(mergedRecorded.count) 条已提交工时记录：\n\(lines)"
            )
        }

        let existingPending = pendingEntries(on: targetDate)
        var entriesToSubmit: [DraftEntry] = []
        var generationNotes: [String] = []

        if !existingPending.isEmpty && options.draftStrategy == .skip {
            return .skipped(
                summary: "今日已有 \(existingPending.count) 条未提交草稿，按策略跳过",
                detail: "任务设置为「已有草稿时保留并跳过」，请前往禅道日志页手动确认提交。",
                actionTitle: "查看草稿",
                actionPluginID: ZentaoLogPlugin.pluginID
            )
        } else if !existingPending.isEmpty && options.draftStrategy == .submitExisting {
            entriesToSubmit = existingPending
            DraftGenerator.recomputeLefts(&entriesToSubmit, tasks: tasks, fallbackTaskID: settings[LogKeys.fallbackTaskID])
            generationNotes.append("使用今日已有未提交草稿（\(entriesToSubmit.count) 条）")
        } else {
            let email = await authorEmail()
            guard !email.isEmpty else {
                return .failed(
                    summary: "未配置 Git 作者邮箱，无法扫描提交",
                    detail: "请在「设置 → 禅道日志 → 仓库与映射」填写提交作者邮箱或配置全局 git user.email。",
                    actionTitle: "去设置",
                    actionSettingsPageID: ZentaoLogPlugin.settingsReposID
                )
            }

            let excluded = Set(mappings.values.filter(\.excluded).map(\.repoPath))
            let targetActivities = await GitScanner.activity(
                repos: repos().filter { !excluded.contains($0) },
                authorEmail: email,
                day: targetDate
            )
            if Calendar.current.isDateInToday(targetDate) {
                todayCommitCount = targetActivities.reduce(0) { $0 + $1.commits.count }
            }
            if dateString == todayString {
                activities = targetActivities
                lastScan = Date()
            }

            if targetActivities.isEmpty {
                return .skipped(
                    summary: "今天未检测到 Git 提交，未自动提交日志",
                    detail: "扫描根目录 \(settings[LogKeys.gitRoot]) 下没有发现 \(email) 今天的提交记录。如需记录非代码工作，请前往禅道日志页手动添加。",
                    shouldNotifyOverride: true,
                    actionTitle: "去手动补写",
                    actionPluginID: ZentaoLogPlugin.pluginID
                )
            }

            let info = context.workCalendar.dayInfo(targetDate)
            let plannedOT = overtimeHours(on: targetDate)
            if !info.isWorkday && plannedOT <= 0 {
                return .skipped(
                    summary: "今天是休息日且未设置加班时长，无需提交日志",
                    detail: "若今天实际需要记录加班工时，请在禅道日志页设置加班时长后再生成提交。",
                    actionTitle: "去设置加班",
                    actionPluginID: ZentaoLogPlugin.pluginID
                )
            }

            let maps = mappings
            var diffs: [String: String] = [:]
            for act in targetActivities where maps[act.repoPath]?.sendDiff == true {
                for c in act.commits { diffs[c.hash] = await GitScanner.diff(repo: act.repoPath, hash: c.hash) }
            }

            let input = DraftInput(
                date: todayString,
                isWorkday: info.isWorkday,
                offDayOvertime: settings[LogKeys.offDayOvertime],
                defaultHours: defaultHours,
                activities: targetActivities,
                mappings: maps,
                openTasks: openTasks,
                lastTasks: store.lastTasks(),
                fallbackTaskID: settings[LogKeys.fallbackTaskID],
                recorded: remoteRecorded,
                diffs: diffs,
                promptTemplate: settings[LogKeys.prompt],
                overtimeHours: plannedOT,
                workEnd: context.workCalendar.workEnd(on: targetDate),
                localSubmissions: localSubmissions,
                pendingDrafts: pendingEntries(forDateString: todayString)
            )
            let provider = context.providers.config(providerKind)
            let output = await DraftGenerator.generate(input, provider: provider.executablePath.isEmpty ? nil : provider)
            guard pendingEntries(forDateString: todayString) == input.pendingDrafts else {
                return .skipped(summary: "生成期间草稿有变动，已保留最新内容", detail: "请确认后重新生成或提交。", actionTitle: "查看草稿", actionPluginID: ZentaoLogPlugin.pluginID)
            }
            let pendingOnly = output.entries.filter { !$0.isRecorded }
            guard setPending(pendingOnly, for: todayString) else {
                return .failed(summary: "未能保存本地草稿", detail: "请检查磁盘空间后重试。")
            }
            if dateString == todayString {
                loadDraftsForCurrentDate()
            }

            if let aiErr = output.aiError {
                if !options.allowFallbackOnAIFailure {
                    return .failed(
                        summary: "AI 生成失败，已保存回退草稿等待手动确认",
                        detail: "AI 错误：\(aiErr)\n已根据提交信息生成草稿并保存，请前往禅道日志页确认后提交。",
                        actionTitle: "查看草稿",
                        actionPluginID: ZentaoLogPlugin.pluginID
                    )
                }
                generationNotes.append("AI 生成失败（\(aiErr)），已按策略使用提交信息拼接结果提交")
            } else if output.usedAI, let sec = output.aiSeconds {
                generationNotes.append("\(provider.kind.displayName) 生成（用时 \(Int(sec)) 秒）")
            } else {
                generationNotes.append("使用提交信息规则生成")
            }

            entriesToSubmit = pendingOnly
        }

        guard !entriesToSubmit.isEmpty else {
            return .skipped(
                summary: "未生成可提交的日志条目",
                detail: "请前往禅道日志页检查今日目标工时、提交记录或任务配置。",
                shouldNotifyOverride: true,
                actionTitle: "查看日志",
                actionPluginID: ZentaoLogPlugin.pluginID
            )
        }

        if options.requireMappedTask && entriesToSubmit.contains(where: \.isFallback) {
            return .failed(
                summary: "存在命中兜底任务的草稿，已暂停自动提交",
                detail: "当前任务启用了「未映射项目命中兜底任务时暂停自动提交」，请前往禅道日志页确认草稿或补充仓库项目映射。",
                actionTitle: "去确认",
                actionPluginID: ZentaoLogPlugin.pluginID
            )
        }

        if entriesToSubmit.contains(where: { $0.taskID == nil || $0.hours <= 0 || $0.work.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return .failed(
                summary: "草稿缺少目标禅道任务或工时无效，已保存草稿",
                detail: "请先在「禅道账号」配置兜底任务，或在「仓库与映射」关联禅道项目后重试。",
                actionTitle: "去配置",
                actionSettingsPageID: ZentaoLogPlugin.settingsAccountID
            )
        }

        isSubmitting = true
        let result = await submitEntries(entriesToSubmit, for: todayString)
        isSubmitting = false
        await loadTasks()

        let totalHours = result.succeeded.reduce(0) { $0 + $1.hours }
        let successLines = result.succeeded.map { d in
            let name = task(d.taskID).map { "#\($0.id) \($0.name)" } ?? (d.taskID.map { "#\($0)" } ?? "未选任务")
            return "- \(name) · \(hoursText(d.hours))h（剩余 \(hoursText(d.left))h）\n  \(d.work.replacingOccurrences(of: "\n", with: " "))"
        }
        var detailSections = generationNotes
        if !successLines.isEmpty {
            detailSections.append("成功提交（\(result.succeeded.count) 条，共 \(hoursText(totalHours))h）：\n" + successLines.joined(separator: "\n"))
        }
        if !result.failures.isEmpty {
            detailSections.append("提交失败（\(result.failures.count) 条）：\n" + result.failures.joined(separator: "\n"))
        }

        if result.failures.isEmpty {
            return .succeeded(
                summary: "已自动提交 \(result.succeeded.count) 条今日日志（共 \(hoursText(totalHours))h）",
                detail: detailSections.joined(separator: "\n\n"),
                actionTitle: "查看日志",
                actionPluginID: ZentaoLogPlugin.pluginID
            )
        } else {
            return .failed(
                summary: "自动提交失败（成功 \(result.succeeded.count) 条，失败 \(result.failures.count) 条）",
                detail: detailSections.joined(separator: "\n\n"),
                actionTitle: "去处理",
                actionPluginID: ZentaoLogPlugin.pluginID
            )
        }
    }

    func refreshTodaySubmitted() {
        let today = WorkCalendar.dayString(Date())
        todaySubmitted = !(recordedByDate[today]?.isEmpty ?? true) || !store.submissions(on: today).isEmpty
    }

    // MARK: 首页一句话记日志

    /// 用 AI 把一句话解析成今天的一条手动日志，加进今天的草稿。返回给用户看的结果。
    func addFromSentence(_ text: String, on day: Date = Date()) async -> String {
        guard isConfigured else { return "❌ 先在设置里填写禅道账号" }
        if tasks.isEmpty { await loadTasks() }
        guard !openTasks.isEmpty else { return "❌ 没拉到禅道任务，先在设置里测试连接" }
        let provider = context.providers.config(context.providers.defaultKind)
        var prompt = """
        把我的一句话解析成一条禅道工时记录。从下面的任务里挑最贴近的 taskId（挑不出来就用兜底任务）；
        hours 是小时数（0.5 的倍数，没说时长就填 1）；work 是中文工作内容，一句话，写业务不写技术细节。

        我说：\(text)

        ## 可选任务

        """
        for t in openTasks { prompt += "- taskId=\(t.id) [\(t.projectName)] \(t.name)\n" }
        if let fb = settings[LogKeys.fallbackTaskID] { prompt += "\n兜底任务：taskId=\(fb)\n" }
        let schema = #"{"type":"object","additionalProperties":false,"required":["taskId","hours","work"],"properties":{"taskId":{"type":"integer"},"hours":{"type":"number"},"work":{"type":"string"}}}"#
        struct R: Decodable { let taskId: Int; let hours: Double; let work: String }
        do {
            let result = try await AIRunner.run(config: provider, prompt: prompt, schema: schema)
            let r = try JSONDecoder().decode(R.self, from: result.json)
            let taskID = openTasks.contains { $0.id == r.taskId } ? r.taskId : settings[LogKeys.fallbackTaskID]
            let hours = max(0.5, (r.hours * 2).rounded() / 2)
            guard !Task.isCancelled else { return "❌ 已取消" }
            guard appendQuickLog(work: r.work, hours: hours, taskID: taskID, on: day) else {
                return "❌ 草稿未能写入本机数据库，请重试"
            }
            let name = task(taskID).map { "#\($0.id) \($0.name)" } ?? "未选任务"
            return "已加到今天的草稿：\(name)，\(hoursText(hours)) 小时。去禅道日志页确认后提交。"
        } catch {
            return "❌ \(error.localizedDescription)"
        }
    }

    /// 直接按收录日期追加，保持日报页当前查看的日期。
    func appendQuickLog(work: String, hours: Double, taskID: Int?, on day: Date) -> Bool {
        let text = work.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, hours.isFinite, hours > 0 else { return false }
        let key = WorkCalendar.dayString(day)
        var entries = pendingEntries(forDateString: key)
        entries.append(DraftEntry(taskID: taskID, hours: hours, left: 0, work: text, isManual: true))
        DraftGenerator.recomputeLefts(&entries, tasks: tasks, fallbackTaskID: settings[LogKeys.fallbackTaskID])
        guard setPending(entries, for: key) else { return false }
        if dateString == key { loadDraftsForCurrentDate() }
        return true
    }

    // MARK: 待办联动

    func todosForCurrentDate() -> [TodoItem] {
        context.todos.items(forDateString: dateString)
    }

    @discardableResult
    func importTodoToDraft(_ item: TodoItem, on targetDate: Date? = nil) -> Bool {
        let day = targetDate ?? date
        let ds = WorkCalendar.dayString(day)
        let trimmedNotes = item.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let work = trimmedNotes.isEmpty ? "1. \(item.title)" : "1. \(item.title)（\(trimmedNotes)）"
        let linkedTaskID = (item.zentaoObjectType == "task" ? item.zentaoObjectID : nil) ?? settings[LogKeys.fallbackTaskID]
        guard appendQuickLog(work: work, hours: max(0.5, item.estimatedHours), taskID: linkedTaskID, on: day) else {
            return false
        }
        context.todos.markLogged(id: item.id, dateString: ds)
        message = "已将「\(item.title)」带入 \(ds) 草稿"
        return true
    }

    func importAllCompletedTodosToDrafts() {
        let candidates = todosForCurrentDate().filter { $0.isCompleted && $0.loggedDate == nil }
        guard !candidates.isEmpty else { return }
        var imported = 0
        for item in candidates {
            if importTodoToDraft(item, on: date) {
                imported += 1
            }
        }
        if imported > 0 {
            message = "已将 \(imported) 条已完成待办带入今日草稿"
        }
    }

    // MARK: 映射

    func setMapping(repo: String, project: (id: Int, name: String)?) {
        var m = mappings[repo] ?? RepoMapping(repoPath: repo, projectID: nil, projectName: "", excluded: false, sendDiff: false)
        m.projectID = project?.id
        m.projectName = project?.name ?? ""
        store.save(m)
        mappings[repo] = m
    }

    func updateMapping(repo: String, _ change: (inout RepoMapping) -> Void) {
        var m = mappings[repo] ?? RepoMapping(repoPath: repo, projectID: nil, projectName: "", excluded: false, sendDiff: false)
        change(&m)
        store.save(m)
        mappings[repo] = m
    }

    /// 禅道项目列表（从我的任务里汇总）。
    var projects: [(id: Int, name: String)] {
        var seen = Set<Int>()
        return tasks.compactMap { t in seen.insert(t.projectID).inserted ? (t.projectID, t.projectName) : nil }
            .sorted { $0.name < $1.name }
    }

    /// 让 AI 推荐仓库 → 禅道项目。
    func suggestMappings(repos: [String: [String]]) async -> [String: Int] {
        let provider = context.providers.config(providerKind)
        guard !provider.executablePath.isEmpty, !projects.isEmpty else { return [:] }
        let keys = DraftGenerator.repoKeys(for: Array(repos.keys))
        let nameCounts = Dictionary(grouping: repos.keys) { ($0 as NSString).lastPathComponent }.mapValues(\.count)
        var prompt = "把我的本地 git 仓库对应到禅道项目。根据仓库标识和最近的提交信息判断；判断不了的 projectId 填 0。输出 JSON 的 repo 字段请原样返回下面列表里的仓库标识。\n\n## 仓库\n"
        for (repo, subjects) in repos.sorted(by: { $0.key < $1.key }) {
            let key = keys[repo] ?? (repo as NSString).lastPathComponent
            prompt += "- \(key)：\(subjects.prefix(6).joined(separator: "；"))\n"
        }
        prompt += "\n## 禅道项目\n" + projects.map { "- projectId=\($0.id) \($0.name)" }.joined(separator: "\n")
        let schema = #"{"type":"object","additionalProperties":false,"required":["mappings"],"properties":{"mappings":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["repo","projectId"],"properties":{"repo":{"type":"string"},"projectId":{"type":"integer"}}}}}}"#
        struct R: Decodable { struct M: Decodable { let repo: String; let projectId: Int }; let mappings: [M] }
        do {
            let result = try await AIRunner.run(config: provider, prompt: prompt, schema: schema)
            let r = try JSONDecoder().decode(R.self, from: result.json)
            var out: [String: Int] = [:]
            for m in r.mappings where m.projectId != 0 {
                if let repo = repos.keys.first(where: {
                    keys[$0] == m.repo
                        || $0 == m.repo
                        || (nameCounts[($0 as NSString).lastPathComponent] == 1 && ($0 as NSString).lastPathComponent == m.repo)
                }) {
                    out[repo] = m.projectId
                }
            }
            return out
        } catch {
            errorMessage = error.localizedDescription
            return [:]
        }
    }
}
