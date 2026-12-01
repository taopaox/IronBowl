import AppKit
import Foundation
import IronBowlKit
import Observation
import SwiftUI
import ZentaoLogPlugin

public nonisolated enum DevToolsTab: String, CaseIterable, Hashable, Sendable {
    case services = "本地服务"
    case ports = "端口管家"
    case http = "HTTP / cURL"
    case hosts = "Hosts 切换"
    case offline = "离线转换"
}

public nonisolated enum DevToolsOfflineSubTab: String, CaseIterable, Hashable, Sendable {
    case timestamp = "时间戳"
    case jwt = "JWT 解析"
    case codec = "编解码与哈希"
    case diff = "文本对比"
}

@Observable
final class DevToolsModel {
    private static let workspaceExtraReposKey = SettingKey<[String]>("workspace.extraRepos", default: [])

    let context: PluginContext
    var activeTab: DevToolsTab = .services
    var activeOfflineTab: DevToolsOfflineSubTab = .timestamp

    var ports: [ListeningPortItem] = []
    var isScanningPorts = false
    var portQuery = ""
    var portGroupScope: PortGroupScope = .all
    var portStatusMessage: String?
    var portErrorMessage: String?

    var selectedServiceID: String?
    var editingServiceDraft: LocalServiceDraft?
    @ObservationIgnored private(set) var serviceManager: LocalServiceManager!

    var httpRequest = HTTPReplayRequest(method: .get, urlString: "https://httpbin.org/get")
    var httpResponse: HTTPReplayResponse?
    var previousHTTPResponse: HTTPReplayResponse?
    var isSendingHTTP = false
    var httpStatusMessage: String?
    var httpErrorMessage: String?

    var selectedHostsProfileID: String?
    var systemHostsContent = ""
    var isApplyingHosts = false
    var hostsStatusMessage: String?
    var hostsErrorMessage: String?

    @ObservationIgnored nonisolated(unsafe) private var replayCurlObserver: NSObjectProtocol?

    @ObservationIgnored private var cachedDevDirsKey: (gitRoot: String, extra: [String], custom: [String])?
    @ObservationIgnored private var cachedDevDirEntries: [DevDirectoryEntry] = []
    @ObservationIgnored private var cachedAllPartitionKey: (ports: [ListeningPortItem], dirPaths: [String])?
    @ObservationIgnored private var cachedAllPartitionValue: PortPartition?
    @ObservationIgnored private var cachedFilteredPartitionKey: (ports: [ListeningPortItem], query: String, dirPaths: [String])?
    @ObservationIgnored private var cachedFilteredPartitionValue: PortPartition?

    struct LocalServiceDraft: Identifiable, Equatable {
        let id = UUID()
        let existingID: String?
        let name: String
        let workingDirectory: String
        let command: String
        let expectedPortText: String
        let envText: String
    }

    init(context: PluginContext) {
        self.context = context
        self.serviceManager = LocalServiceManager { [weak self] in
            await self?.refreshPorts()
        }
        self.selectedServiceID = context.settings[DevToolsKeys.localServices].first?.id
        self.selectedHostsProfileID = context.settings[DevToolsKeys.hostsProfiles].first?.id
        self.systemHostsContent = (try? HostsSystemWriter.readSystemHosts()) ?? ""
        self.replayCurlObserver = NotificationCenter.default.addObserver(
            forName: .ironBowlReplayCurlInDevTools,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let curlText = note.object as? String else { return }
            MainActor.assumeIsolated {
                self?.activeTab = .http
                self?.importCurl(curlText)
            }
        }
    }

    deinit {
        if let replayCurlObserver {
            NotificationCenter.default.removeObserver(replayCurlObserver)
        }
    }

    var watchedPorts: [Int] {
        get { context.settings[DevToolsKeys.watchedPorts] }
        set { context.settings[DevToolsKeys.watchedPorts] = newValue }
    }

    var customDevDirectories: [String] {
        get { context.settings[DevToolsKeys.devDirectories] }
        set { context.settings[DevToolsKeys.devDirectories] = newValue }
    }

    var localServices: [LocalServiceConfig] {
        get { context.settings[DevToolsKeys.localServices] }
        set { context.settings[DevToolsKeys.localServices] = newValue }
    }

    var httpSavedRequests: [HTTPReplayRequest] {
        get { context.settings[DevToolsKeys.httpSavedRequests] }
        set { context.settings[DevToolsKeys.httpSavedRequests] = newValue }
    }

    var httpRecentHistory: [HTTPReplayHistoryItem] {
        get { context.settings[DevToolsKeys.httpRecentHistory] }
        set { context.settings[DevToolsKeys.httpRecentHistory] = newValue }
    }

    var httpEnvVariables: [HTTPEnvVariable] {
        get { context.settings[DevToolsKeys.httpEnvVariables] }
        set { context.settings[DevToolsKeys.httpEnvVariables] = newValue }
    }

    var hostsProfiles: [HostsProfile] {
        get { context.settings[DevToolsKeys.hostsProfiles] }
        set { context.settings[DevToolsKeys.hostsProfiles] = newValue }
    }

    var enabledHostsProfiles: [HostsProfile] {
        hostsProfiles.filter(\.isEnabled)
    }

    var hostsHasPendingChanges: Bool {
        let desired = HostsFileProcessor.buildManagedBlock(profiles: hostsProfiles)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let actual = (HostsFileProcessor.extractManagedBlock(from: systemHostsContent) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return desired != actual
    }

    var hostsValidationIssues: [HostsValidationIssue] {
        enabledHostsProfiles.flatMap { profile in
            HostsFileProcessor.parseEntries(from: profile.content, profileID: profile.id, profileName: profile.name).issues
        }
    }

    var hostsConflicts: [HostsDomainConflict] {
        HostsFileProcessor.detectConflicts(in: hostsProfiles)
    }

    func reloadSystemHosts() {
        do {
            systemHostsContent = try HostsSystemWriter.readSystemHosts()
            hostsErrorMessage = nil
        } catch {
            hostsErrorMessage = error.localizedDescription
        }
    }

    func createHostsProfile() {
        let nextIndex = hostsProfiles.count + 1
        let created = HostsProfile(
            name: "环境 \(nextIndex)",
            content: "# 示例映射\n127.0.0.1 dev.local.example\n"
        )
        var list = hostsProfiles
        list.append(created)
        hostsProfiles = list
        selectedHostsProfileID = created.id
        hostsStatusMessage = nil
        hostsErrorMessage = nil
    }

    func updateHostsProfile(id: String, name: String? = nil, notes: String? = nil, content: String? = nil) {
        guard let index = hostsProfiles.firstIndex(where: { $0.id == id }) else { return }
        var list = hostsProfiles
        if let name { list[index].name = name }
        if let notes { list[index].notes = notes }
        if let content { list[index].content = content }
        list[index].updatedAt = Date()
        hostsProfiles = list
    }

    func setHostsProfileEnabled(id: String, enabled: Bool) {
        var list = hostsProfiles
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].isEnabled = enabled
        list[idx].updatedAt = Date()
        hostsProfiles = list
    }

    func activateOnlyHostsProfile(id: String) {
        var list = hostsProfiles
        for idx in list.indices {
            list[idx].isEnabled = (list[idx].id == id)
            list[idx].updatedAt = Date()
        }
        hostsProfiles = list
    }

    func disableAllHostsProfiles() {
        var list = hostsProfiles
        for idx in list.indices {
            list[idx].isEnabled = false
            list[idx].updatedAt = Date()
        }
        hostsProfiles = list
    }

    func deleteHostsProfile(id: String) {
        hostsProfiles = hostsProfiles.filter { $0.id != id }
        if selectedHostsProfileID == id {
            selectedHostsProfileID = hostsProfiles.first?.id
        }
    }

    func applyHostsToSystem() async {
        guard !isApplyingHosts else { return }
        isApplyingHosts = true
        hostsErrorMessage = nil
        hostsStatusMessage = nil
        defer { isApplyingHosts = false }

        let currentSystem: String
        do {
            currentSystem = try HostsSystemWriter.readSystemHosts()
            systemHostsContent = currentSystem
        } catch {
            hostsErrorMessage = error.localizedDescription
            return
        }

        let merged = HostsFileProcessor.merge(systemContent: currentSystem, profiles: hostsProfiles)
        switch await HostsSystemWriter.applyToSystem(mergedContent: merged) {
        case .success:
            reloadSystemHosts()
            let activeCount = enabledHostsProfiles.count
            hostsStatusMessage = activeCount > 0
                ? "已写入系统 /etc/hosts 并刷新 DNS 缓存（启用 \(activeCount) 个分组）。"
                : "已清理托管区块、还原系统 /etc/hosts 并刷新 DNS 缓存。"
        case .failure(.userCancelled):
            hostsStatusMessage = HostsApplyError.userCancelled.localizedDescription
        case .failure(let err):
            hostsErrorMessage = err.localizedDescription
        }
    }

    var bearerTokenInRequest: String? {
        for header in httpRequest.headers where header.isEnabled {
            if header.name.caseInsensitiveCompare("Authorization") == .orderedSame {
                let resolved = HTTPReplayEngine.resolveVariables(in: header.value, variables: httpEnvVariables)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if resolved.lowercased().hasPrefix("bearer ") {
                    let token = String(resolved.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !token.isEmpty { return token }
                }
            }
        }
        return nil
    }

    func importCurl(_ raw: String) {
        httpErrorMessage = nil
        httpStatusMessage = nil
        switch CurlParser.parse(raw) {
        case .success(let parsed):
            httpRequest = parsed
            httpStatusMessage = "已成功从 cURL 导入 \(parsed.method.rawValue) 请求（\(parsed.headers.count) 个请求头）"
        case .failure(let err):
            httpErrorMessage = err.localizedDescription
        }
    }

    func saveCurrentHTTPRequest(name: String) {
        var copy = httpRequest
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.name = cleanName.isEmpty ? copy.displayName : cleanName
        copy.updatedAt = Date()
        var list = httpSavedRequests
        if let idx = list.firstIndex(where: { $0.id == copy.id }) {
            list[idx] = copy
        } else {
            list.insert(copy, at: 0)
        }
        httpSavedRequests = list
        httpRequest = copy
        httpStatusMessage = "已收藏请求「\(copy.displayName)」"
    }

    func deleteSavedHTTPRequest(id: String) {
        httpSavedRequests = httpSavedRequests.filter { $0.id != id }
    }

    func sendHTTPRequest() async {
        guard !isSendingHTTP else { return }
        isSendingHTTP = true
        httpErrorMessage = nil
        httpStatusMessage = nil
        defer { isSendingHTTP = false }

        let snapshot = httpRequest
        do {
            let response = try await HTTPReplayEngine.send(snapshot, variables: httpEnvVariables)
            if let current = httpResponse {
                previousHTTPResponse = current
            }
            httpResponse = response
            var history = httpRecentHistory
            history.insert(
                HTTPReplayHistoryItem(
                    request: snapshot,
                    statusCode: response.statusCode,
                    durationMs: response.durationMs
                ),
                at: 0
            )
            if history.count > 30 {
                history = Array(history.prefix(30))
            }
            httpRecentHistory = history
        } catch {
            httpErrorMessage = error.localizedDescription
            var history = httpRecentHistory
            history.insert(
                HTTPReplayHistoryItem(
                    request: snapshot,
                    errorMessage: error.localizedDescription
                ),
                at: 0
            )
            if history.count > 30 {
                history = Array(history.prefix(30))
            }
            httpRecentHistory = history
        }
    }

    var activeServiceCount: Int {
        serviceManager.activeServiceCount(in: localServices)
    }

    func saveService(_ config: LocalServiceConfig) {
        var list = localServices
        if let idx = list.firstIndex(where: { $0.id == config.id }) {
            list[idx] = config
        } else {
            list.append(config)
        }
        localServices = list
        selectedServiceID = config.id
    }

    func deleteService(id: String) async {
        await serviceManager.stop(serviceID: id)
        localServices = localServices.filter { $0.id != id }
        if selectedServiceID == id {
            selectedServiceID = localServices.first?.id
        }
    }

    func portOccupant(for service: LocalServiceConfig) -> ListeningPortItem? {
        guard let expected = service.expectedPort else { return nil }
        return ports.first { $0.port == expected }
    }

    func openCreateServiceFromPort(_ entry: GroupedListeningPort) {
        let item = entry.item
        let dir: String = {
            if let matched = entry.directoryMatch?.matchedDirectory, !matched.isEmpty { return matched }
            if !item.workingDirectory.isEmpty, item.workingDirectory != "/" { return item.workingDirectory }
            return effectiveDevDirectoryPaths.first ?? ""
        }()
        let baseName = entry.directoryMatch?.projectLabel.split(separator: "/").last.map(String.init)
            ?? item.processName
        editingServiceDraft = LocalServiceDraft(
            existingID: nil,
            name: "\(baseName) (:\(item.port))",
            workingDirectory: dir,
            command: item.commandLine,
            expectedPortText: "\(item.port)",
            envText: ""
        )
    }

    var effectiveDevDirectoryEntries: [DevDirectoryEntry] {
        let gitRoot = GitScanner.configuredGitRoot(settings: context.settings)
        let extra = context.settings[Self.workspaceExtraReposKey]
        let custom = customDevDirectories
        if let cachedKey = cachedDevDirsKey,
           cachedKey.gitRoot == gitRoot && cachedKey.extra == extra && cachedKey.custom == custom {
            return cachedDevDirEntries
        }

        var candidates: [(String, DevDirectorySource)] = []
        if !gitRoot.isEmpty {
            candidates.append((gitRoot, .gitRoot))
        }
        for repo in extra {
            candidates.append((repo, .workspaceExtra))
        }
        for dir in custom {
            candidates.append((dir, .custom))
        }

        var seen = Set<String>()
        var result: [DevDirectoryEntry] = []
        for (raw, source) in candidates {
            let normalized = PortDirectoryMatcher.normalizePath(raw, resolveSymlinks: true)
            guard PortDirectoryMatcher.isUsableRootDirectory(normalized),
                  seen.insert(normalized).inserted else {
                continue
            }
            result.append(DevDirectoryEntry(path: normalized, source: source))
        }
        cachedDevDirsKey = (gitRoot, extra, custom)
        cachedDevDirEntries = result
        return result
    }

    var effectiveDevDirectoryPaths: [String] {
        effectiveDevDirectoryEntries.map(\.path)
    }

    var activeWatchedCount: Int {
        let watched = Set(watchedPorts)
        return Set(ports.map(\.port)).intersection(watched).count
    }

    var allPartition: PortPartition {
        let currentPorts = ports
        let dirPaths = effectiveDevDirectoryPaths
        if let key = cachedAllPartitionKey,
           let val = cachedAllPartitionValue,
           key.ports == currentPorts && key.dirPaths == dirPaths {
            return val
        }
        let computed = PortDirectoryMatcher.partition(currentPorts, devDirectories: dirPaths)
        cachedAllPartitionKey = (currentPorts, dirPaths)
        cachedAllPartitionValue = computed
        return computed
    }

    var filteredPorts: [ListeningPortItem] {
        let q = portQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ports }
        let devDirs = effectiveDevDirectoryPaths
        return ports.filter { item in
            if "\(item.port)".contains(q)
                || item.processName.localizedCaseInsensitiveContains(q)
                || item.commandLine.localizedCaseInsensitiveContains(q)
                || item.workingDirectory.localizedCaseInsensitiveContains(q)
                || "\(item.pid)".contains(q) {
                return true
            }
            if let match = PortDirectoryMatcher.match(item: item, devDirectories: devDirs),
               match.projectLabel.localizedCaseInsensitiveContains(q)
                || match.matchedDirectory.localizedCaseInsensitiveContains(q) {
                return true
            }
            return false
        }
    }

    var filteredPartition: PortPartition {
        let currentPorts = ports
        let q = portQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let dirPaths = effectiveDevDirectoryPaths
        if q.isEmpty {
            return allPartition
        }
        if let key = cachedFilteredPartitionKey,
           let val = cachedFilteredPartitionValue,
           key.ports == currentPorts && key.query == q && key.dirPaths == dirPaths {
            return val
        }
        let computed = PortDirectoryMatcher.partition(filteredPorts, devDirectories: dirPaths)
        cachedFilteredPartitionKey = (currentPorts, q, dirPaths)
        cachedFilteredPartitionValue = computed
        return computed
    }

    func refreshPorts() async {
        guard !isScanningPorts else { return }
        isScanningPorts = true
        defer { isScanningPorts = false }
        ports = await PortScanner.scanListeningPorts()
    }

    func addDevDirectory(_ rawPath: String) {
        portErrorMessage = nil
        portStatusMessage = nil

        let normalized = PortDirectoryMatcher.normalizePath(rawPath, resolveSymlinks: true)
        var isDir: ObjCBool = false
        guard PortDirectoryMatcher.isUsableRootDirectory(normalized) else {
            portErrorMessage = "不能选择根目录或用户主目录作为开发目录，请选择具体的代码项目目录。"
            return
        }
        guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue else {
            portErrorMessage = "所选路径不存在或不是文件夹：\(rawPath)"
            return
        }
        if effectiveDevDirectoryPaths.contains(normalized) {
            portStatusMessage = "目录「\((normalized as NSString).lastPathComponent)」已在开发目录监控范围内"
            return
        }

        var list = customDevDirectories
        list.append(normalized)
        customDevDirectories = list
        portStatusMessage = "已添加开发目录：\((normalized as NSString).lastPathComponent)"
    }

    func removeDevDirectory(_ path: String) {
        portErrorMessage = nil
        portStatusMessage = nil
        let target = PortDirectoryMatcher.normalizePath(path, resolveSymlinks: true)
        let targetRaw = PortDirectoryMatcher.normalizePath(path, resolveSymlinks: false)
        customDevDirectories = customDevDirectories.filter { entry in
            let norm = PortDirectoryMatcher.normalizePath(entry, resolveSymlinks: true)
            let rawNorm = PortDirectoryMatcher.normalizePath(entry, resolveSymlinks: false)
            return norm != target && rawNorm != targetRaw && entry != path
        }
        portStatusMessage = "已移除自定义开发目录：\((target as NSString).lastPathComponent)"
    }

    func revealDirectory(_ path: String) {
        let normalized = PortDirectoryMatcher.normalizePath(path, resolveSymlinks: true)
        guard !normalized.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: normalized, isDirectory: true)])
    }

    func openRepoRootSettings() {
        context.openSettings(ZentaoLogPlugin.settingsReposID)
    }

    func killPort(_ item: ListeningPortItem, force: Bool) async {
        portErrorMessage = nil
        portStatusMessage = nil
        switch PortScanner.terminateProcess(pid: item.pid, force: force) {
        case .success:
            portStatusMessage = "已向 \(item.processName)（PID \(item.pid) · 端口 \(item.port)）发送\(force ? "强制终止" : "优雅退出")信号"
            try? await Task.sleep(for: .milliseconds(400))
            await refreshPorts()
        case .failure(let err):
            portErrorMessage = err.localizedDescription
        }
    }
}

/// 研发工具箱插件：本地端口管家与常用离线编解码工具。
public final class DevToolsPlugin: IronBowlPlugin {
    public static let pluginID = "devtools"
    public static let settingsID = "devtools.settings"

    public let id = DevToolsPlugin.pluginID
    public let title = "研发工具"
    public let sidebarSection: String? = "研发"
    public let systemImage = "wrench.and.screwdriver"

    var model: DevToolsModel?

    public init() {}

    public func start(context: PluginContext) {
        let m = DevToolsModel(context: context)
        self.model = m
        Task { await m.refreshPorts() }
    }

    public func stop() {
        model?.serviceManager.stopAllServicesSync()
        model = nil
    }

    public func makeMainView() -> AnyView {
        guard let model else { return AnyView(ProgressView()) }
        return AnyView(DevToolsMainView(model: model))
    }

    public var settingsPages: [SettingsPage] {
        guard let model else { return [] }
        return [
            SettingsPage(id: Self.settingsID, title: "研发工具", systemImage: systemImage) {
                AnyView(DevToolsSettingsView(model: model))
            },
        ]
    }

    public var menuBarItems: [MenuBarItem] {
        guard let model else { return [] }
        return [
            MenuBarItem(id: "devtools.services", title: "运行中的本地服务") {
                let count = model.activeServiceCount
                return count > 0 ? "服务 \(count)" : nil
            },
            MenuBarItem(id: "devtools.hosts", title: "当前生效的 Hosts 环境") {
                let enabled = model.enabledHostsProfiles
                guard !enabled.isEmpty else { return nil }
                if enabled.count == 1 {
                    let name = enabled[0].name.trimmingCharacters(in: .whitespacesAndNewlines)
                    return "Hosts \(name.isEmpty ? "自定义" : name)"
                }
                return "Hosts \(enabled.count)组"
            },
            MenuBarItem(id: "devtools.ports", title: "关注端口活跃数") {
                let count = model.activeWatchedCount
                return count > 0 ? "端口 \(count)" : nil
            },
        ]
    }

    public var quickActions: [QuickAction] {
        guard let model else { return [] }
        return [
            QuickAction(id: "devtools.services", title: "本地服务", systemImage: "play.square.stack") {
                model.activeTab = .services
                model.context.openPlugin(Self.pluginID)
            },
            QuickAction(id: "devtools.ports", title: "查看本地端口", systemImage: "network") {
                model.activeTab = .ports
                model.context.openPlugin(Self.pluginID)
                Task { await model.refreshPorts() }
            },
        ]
    }

    public var paletteCommands: [PaletteCommand] {
        guard let model else { return [] }
        var cmds: [PaletteCommand] = [
            PaletteCommand(
                id: "devtools.tab.services",
                title: "打开本地服务面板",
                subtitle: "一键启停开发服务与查看实时日志",
                keywords: ["service", "dev", "server", "服务", "启动"],
                systemImage: "play.square.stack"
            ) {
                model.activeTab = .services
                model.context.openPlugin(Self.pluginID)
            },
            PaletteCommand(
                id: "devtools.tab.ports",
                title: "打开端口管家",
                subtitle: "扫描本机监听端口并清理冲突进程",
                keywords: ["port", "lsof", "kill", "端口"],
                systemImage: "network"
            ) {
                model.activeTab = .ports
                model.context.openPlugin(Self.pluginID)
                Task { await model.refreshPorts() }
            },
            PaletteCommand(
                id: "devtools.tab.http",
                title: "打开 HTTP / cURL 重放",
                subtitle: "导入 cURL 重放请求、管理环境变量与对比响应",
                keywords: ["http", "curl", "api", "postman", "接口"],
                systemImage: "paperplane"
            ) {
                model.activeTab = .http
                model.context.openPlugin(Self.pluginID)
            },
            PaletteCommand(
                id: "devtools.tab.hosts",
                title: "打开 Hosts 环境切换",
                subtitle: "分组管理并安全切换系统 /etc/hosts",
                keywords: ["hosts", "dns", "env", "环境", "域名"],
                systemImage: "network.badge.shield.half.filled"
            ) {
                model.activeTab = .hosts
                model.reloadSystemHosts()
                model.context.openPlugin(Self.pluginID)
            },
        ]
        for svc in model.localServices.prefix(8) {
            let isActive = model.serviceManager.runtime(for: svc.id).status.isActive
            cmds.append(PaletteCommand(
                id: "devtools.service.toggle.\(svc.id)",
                title: "\(isActive ? "停止" : "启动")服务：\(svc.name)",
                subtitle: svc.command,
                keywords: ["service", "服务", svc.name],
                systemImage: isActive ? "stop.circle" : "play.circle",
                badge: isActive ? "运行中" : "已停止"
            ) {
                model.activeTab = .services
                model.selectedServiceID = svc.id
                model.context.openPlugin(Self.pluginID)
                Task {
                    if isActive {
                        await model.serviceManager.stop(serviceID: svc.id)
                    } else {
                        await model.serviceManager.start(svc)
                    }
                }
            })
        }
        for profile in model.hostsProfiles.prefix(8) {
            let cleanName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = cleanName.isEmpty ? "未命名分组" : cleanName
            cmds.append(PaletteCommand(
                id: "devtools.hosts.activate.\(profile.id)",
                title: "切换 Hosts：\(displayName)",
                subtitle: "仅启用该分组并前往 Hosts 面板应用到系统",
                keywords: ["hosts", "dns", "环境", displayName],
                systemImage: "network.badge.shield.half.filled",
                badge: profile.isEnabled ? "已启用" : nil
            ) {
                model.activateOnlyHostsProfile(id: profile.id)
                model.selectedHostsProfileID = profile.id
                model.activeTab = .hosts
                model.reloadSystemHosts()
                model.context.openPlugin(Self.pluginID)
            })
        }
        return cmds
    }

    public var homeCards: [HomeCard] {
        guard let model else { return [] }
        return [
            HomeCard(
                id: "devtools.ports",
                label: "本地服务与端口",
                value: {
                    let active = model.activeServiceCount
                    return active > 0 ? "\(active) 运行中" : "\(model.ports.count) 端口"
                },
                detail: {
                    let configured = model.localServices.count
                    let devCount = model.allPartition.devDirectoryItems.count
                    if configured > 0 {
                        return "已配服务 \(configured) 个 · 开发端口 \(devCount) 个"
                    }
                    let watched = model.activeWatchedCount
                    return watched > 0 ? "常用端口 \(watched) 个监听中" : "本地服务启停 & TCP 端口管家"
                },
                action: {
                    model.context.openPlugin(Self.pluginID)
                }
            ),
        ]
    }
}
