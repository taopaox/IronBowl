import Darwin
import Foundation
import IronBowlKit
import Observation

/// 本地服务配置条目，持久化于 `devtools.localServices`。
public nonisolated struct LocalServiceConfig: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var workingDirectory: String
    public var command: String
    public var expectedPort: Int?
    public var envText: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        workingDirectory: String,
        command: String,
        expectedPort: Int? = nil,
        envText: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.workingDirectory = workingDirectory
        self.command = command
        self.expectedPort = expectedPort
        self.envText = envText
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 解析逐行 `KEY=VALUE` 环境变量文本，跳过空行与 `#` 注释行并剥离外层引号。
    public func parsedEnvironment() -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in envText.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            var line = trimmed
            if line.hasPrefix("export ") {
                line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            }
            guard let eqIndex = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eqIndex]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            var val = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespaces)
            if (val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2)
                || (val.hasPrefix("'") && val.hasSuffix("'") && val.count >= 2) {
                val = String(val.dropFirst().dropLast())
            }
            result[key] = val
        }
        return result
    }
}

/// 自动探测到的项目启动命令建议。
public nonisolated struct LocalServiceSuggestion: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let command: String
    public let expectedPort: Int?
    public let source: String

    public init(id: String, name: String, command: String, expectedPort: Int?, source: String) {
        self.id = id
        self.name = name
        self.command = command
        self.expectedPort = expectedPort
        self.source = source
    }
}

/// 根据项目目录下的构建描述文件推导常见本地服务启动命令。
public nonisolated enum LocalServiceDetector {
    public static func detectSuggestions(in rawDirectory: String) -> [LocalServiceSuggestion] {
        let dir = PortDirectoryMatcher.normalizePath(rawDirectory)
        guard !dir.isEmpty else { return [] }
        let fm = FileManager.default
        let baseURL = URL(fileURLWithPath: dir, isDirectory: true)
        let folderName = baseURL.lastPathComponent.isEmpty ? "service" : baseURL.lastPathComponent
        var suggestions: [LocalServiceSuggestion] = []

        // 1. Node / Frontend 项目（package.json）
        let pkgURL = baseURL.appending(path: "package.json")
        if let data = try? Data(contentsOf: pkgURL),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let scripts = root["scripts"] as? [String: Any] {
            let runner: String = {
                if fm.fileExists(atPath: baseURL.appending(path: "pnpm-lock.yaml").path) { return "pnpm" }
                if fm.fileExists(atPath: baseURL.appending(path: "yarn.lock").path) { return "yarn" }
                if fm.fileExists(atPath: baseURL.appending(path: "bun.lock").path)
                    || fm.fileExists(atPath: baseURL.appending(path: "bun.lockb").path) { return "bun run" }
                return "npm run"
            }()
            let deps = (root["dependencies"] as? [String: Any]) ?? [:]
            let devDeps = (root["devDependencies"] as? [String: Any]) ?? [:]
            let preferredScripts = ["dev", "start", "serve", "preview"]
            for key in preferredScripts {
                guard let scriptCmd = scripts[key] as? String, !scriptCmd.isEmpty else { continue }
                let fullCmd = (runner == "pnpm" || runner == "yarn") ? "\(runner) \(key)" : "\(runner) \(key)"
                let port = inferPort(script: scriptCmd, dependencies: deps, devDependencies: devDeps)
                suggestions.append(LocalServiceSuggestion(
                    id: "pkg.\(key)",
                    name: "\(folderName) (\(key))",
                    command: fullCmd,
                    expectedPort: port,
                    source: "package.json"
                ))
            }
        }

        // 2. Docker Compose
        for composeFile in ["docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml"] {
            if fm.fileExists(atPath: baseURL.appending(path: composeFile).path) {
                suggestions.append(LocalServiceSuggestion(
                    id: "compose",
                    name: "\(folderName) (Compose)",
                    command: "docker compose up",
                    expectedPort: nil,
                    source: composeFile
                ))
                break
            }
        }

        // 3. Go
        if fm.fileExists(atPath: baseURL.appending(path: "go.mod").path) {
            suggestions.append(LocalServiceSuggestion(
                id: "go",
                name: "\(folderName) (Go)",
                command: "go run .",
                expectedPort: 8080,
                source: "go.mod"
            ))
        }

        // 4. Rust
        if fm.fileExists(atPath: baseURL.appending(path: "Cargo.toml").path) {
            suggestions.append(LocalServiceSuggestion(
                id: "cargo",
                name: "\(folderName) (Cargo)",
                command: "cargo run",
                expectedPort: nil,
                source: "Cargo.toml"
            ))
        }

        // 5. Java / Maven
        if fm.fileExists(atPath: baseURL.appending(path: "pom.xml").path) {
            suggestions.append(LocalServiceSuggestion(
                id: "maven",
                name: "\(folderName) (Spring Boot)",
                command: "mvn spring-boot:run",
                expectedPort: 8080,
                source: "pom.xml"
            ))
        }

        return suggestions
    }

    private static func inferPort(
        script: String,
        dependencies: [String: Any],
        devDependencies: [String: Any]
    ) -> Int? {
        let lower = script.lowercased()
        if let explicit = matchPortFlag(in: lower) { return explicit }
        if lower.contains("vite") || dependencies["vite"] != nil || devDependencies["vite"] != nil {
            return 5173
        }
        if lower.contains("next") || lower.contains("nuxt") || lower.contains("react-scripts")
            || dependencies["next"] != nil || dependencies["nuxt"] != nil {
            return 3000
        }
        return nil
    }

    private static func matchPortFlag(in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:--port|-p)\s*[=\s]?\s*(\d{2,5})"#) else {
            return nil
        }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        let portStr = ns.substring(with: match.range(at: 1))
        guard let port = Int(portStr), (1...65535).contains(port) else { return nil }
        return port
    }
}

/// 进程树检索与日志清理纯函数。
public nonisolated enum LocalServiceProcessTree {
    /// 解析 `ps -eo pid=,ppid=` 输出，按后序遍历返回 `rootPID` 及其全部后代 PID（先子后父，过滤 `<= 1` 及自身进程）。
    public static func descendantPIDs(
        of rootPID: Int32,
        psOutput: String,
        selfPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> [Int32] {
        guard rootPID > 1, rootPID != selfPID else { return [] }
        var childrenByParent: [Int32: [Int32]] = [:]
        for rawLine in psOutput.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  pid > 1, pid != selfPID else {
                continue
            }
            childrenByParent[ppid, default: []].append(pid)
        }

        var ordered: [Int32] = []
        var visited: Set<Int32> = []
        func dfs(_ pid: Int32) {
            guard visited.insert(pid).inserted else { return }
            for child in (childrenByParent[pid] ?? []).sorted() {
                dfs(child)
            }
            ordered.append(pid)
        }
        dfs(rootPID)
        return ordered
    }

    /// 剥离 ANSI 终端控制转义序列（如颜色、光标移动）。
    public static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        guard let regex = try? NSRegularExpression(pattern: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }
}

/// 本地服务运行状态。
public nonisolated enum LocalServiceStatus: Equatable, Sendable {
    case stopped
    case starting(pid: Int32, startedAt: Date)
    case running(pid: Int32, startedAt: Date)
    case stopping(pid: Int32)
    case failed(exitCode: Int32, message: String)

    public var isActive: Bool {
        switch self {
        case .starting, .running, .stopping: true
        case .stopped, .failed: false
        }
    }

    public var runningPID: Int32? {
        switch self {
        case .starting(let pid, _), .running(let pid, _), .stopping(let pid): pid
        case .stopped, .failed: nil
        }
    }

    public var startedAt: Date? {
        switch self {
        case .starting(_, let date), .running(_, let date): date
        case .stopped, .stopping, .failed: nil
        }
    }

    public var label: String {
        switch self {
        case .stopped: "已停止"
        case .starting: "启动中"
        case .running: "运行中"
        case .stopping: "停止中"
        case .failed(let code, _): "异常退出 (\(code))"
        }
    }
}

/// 单行本地服务日志。
public nonisolated struct LocalServiceLogLine: Identifiable, Sendable, Equatable {
    public enum Stream: Sendable, Equatable {
        case stdout
        case stderr
        case system
    }

    public let id: UUID
    public let timestamp: Date
    public let stream: Stream
    public let text: String

    public init(id: UUID = UUID(), timestamp: Date = Date(), stream: Stream, text: String) {
        self.id = id
        self.timestamp = timestamp
        self.stream = stream
        self.text = text
    }
}

/// 单个本地服务的运行时状态盒（不持久化到 SQLite）。
@Observable
public final class LocalServiceRuntime {
    public let serviceID: String
    public var status: LocalServiceStatus = .stopped
    public var logs: [LocalServiceLogLine] = []

    @ObservationIgnored var process: Process?
    @ObservationIgnored var rootPID: Int32?
    @ObservationIgnored var stdoutPipe: Pipe?
    @ObservationIgnored var stderrPipe: Pipe?
    @ObservationIgnored var pendingLines: [LocalServiceLogLine] = []
    @ObservationIgnored var flushScheduled = false
    @ObservationIgnored var manualStopRequested = false

    private static let maxLogCount = 1000

    public init(serviceID: String) {
        self.serviceID = serviceID
    }

    func appendLog(_ line: LocalServiceLogLine) {
        pendingLines.append(line)
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.flushLogs()
        }
    }

    func flushLogs() {
        flushScheduled = false
        guard !pendingLines.isEmpty else { return }
        logs.append(contentsOf: pendingLines)
        pendingLines.removeAll(keepingCapacity: true)
        if logs.count > Self.maxLogCount {
            logs.removeFirst(logs.count - Self.maxLogCount)
        }
    }

    func clearLogs() {
        pendingLines.removeAll()
        logs.removeAll()
    }
}

private nonisolated final class ServiceLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let stream: LocalServiceLogLine.Stream
    private let onLine: @Sendable (LocalServiceLogLine) -> Void

    init(stream: LocalServiceLogLine.Stream, onLine: @escaping @Sendable (LocalServiceLogLine) -> Void) {
        self.stream = stream
        self.onLine = onLine
    }

    func append(_ data: Data) {
        var emitted: [String] = []
        lock.lock()
        buffer.append(data)
        while let idx = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            var slice = buffer[..<idx]
            if slice.last == UInt8(ascii: "\r") {
                slice = slice.dropLast()
            }
            let raw = String(decoding: slice, as: UTF8.self)
            emitted.append(LocalServiceProcessTree.stripANSI(raw))
            buffer.removeSubrange(...idx)
        }
        lock.unlock()
        for line in emitted {
            onLine(LocalServiceLogLine(stream: stream, text: line))
        }
    }

    func flush() {
        lock.lock()
        let remaining = buffer
        buffer.removeAll(keepingCapacity: false)
        lock.unlock()
        guard !remaining.isEmpty else { return }
        let trimmed = remaining.last == UInt8(ascii: "\r") ? remaining.dropLast() : remaining[...]
        let line = LocalServiceProcessTree.stripANSI(String(decoding: trimmed, as: UTF8.self))
        if !line.isEmpty {
            onLine(LocalServiceLogLine(stream: stream, text: line))
        }
    }
}

/// 本地服务启停与日志管理器。
@Observable
public final class LocalServiceManager {
    private var runtimes: [String: LocalServiceRuntime] = [:]
    @ObservationIgnored private let onPortsMaybeChanged: @MainActor () async -> Void

    public init(onPortsMaybeChanged: @escaping @MainActor () async -> Void = {}) {
        self.onPortsMaybeChanged = onPortsMaybeChanged
    }

    public func runtime(for serviceID: String) -> LocalServiceRuntime {
        if let existing = runtimes[serviceID] {
            return existing
        }
        let created = LocalServiceRuntime(serviceID: serviceID)
        runtimes[serviceID] = created
        return created
    }

    public func activeServiceCount(in configs: [LocalServiceConfig]) -> Int {
        configs.count { runtime(for: $0.id).status.isActive }
    }

    public func start(_ config: LocalServiceConfig) async {
        let rt = runtime(for: config.id)
        guard !rt.status.isActive else { return }

        let trimmedCmd = config.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.isEmpty else {
            rt.status = .failed(exitCode: -1, message: "启动命令不能为空")
            rt.appendLog(LocalServiceLogLine(stream: .system, text: "[错误] 启动命令为空，无法启动。"))
            return
        }

        let dir = PortDirectoryMatcher.normalizePath(config.workingDirectory)
        var isDir: ObjCBool = false
        guard !dir.isEmpty, FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else {
            rt.status = .failed(exitCode: -1, message: "工作目录不存在：\(config.workingDirectory)")
            rt.appendLog(LocalServiceLogLine(stream: .system, text: "[错误] 工作目录不存在：\(config.workingDirectory)"))
            return
        }

        rt.manualStopRequested = false
        let startedAt = Date()
        rt.status = .starting(pid: 0, startedAt: startedAt)
        rt.appendLog(LocalServiceLogLine(stream: .system, text: ">>> 启动服务「\(config.name)」: \(trimmedCmd)"))

        var env = ProcessInfo.processInfo.environment
        if let path = await Shell.loginShellPATH(), !path.isEmpty {
            env["PATH"] = path
        }
        for (k, v) in config.parsedEnvironment() {
            env[k] = v
        }
        env["FORCE_COLOR"] = "0"
        env["NO_COLOR"] = "1"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", trimmedCmd]
        process.currentDirectoryURL = URL(fileURLWithPath: dir, isDirectory: true)
        process.environment = env
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outBuffer = ServiceLineBuffer(stream: .stdout) { line in
            Task { @MainActor [weak rt] in rt?.appendLog(line) }
        }
        let errBuffer = ServiceLineBuffer(stream: .stderr) { line in
            Task { @MainActor [weak rt] in rt?.appendLog(line) }
        }

        outPipe.fileHandleForReading.readabilityHandler = { fh in
            let data = fh.availableData
            if !data.isEmpty { outBuffer.append(data) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { fh in
            let data = fh.availableData
            if !data.isEmpty { errBuffer.append(data) }
        }

        process.terminationHandler = { [weak self, weak rt] proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let remOut = outPipe.fileHandleForReading.readDataToEndOfFile()
            if !remOut.isEmpty { outBuffer.append(remOut) }
            outBuffer.flush()
            let remErr = errPipe.fileHandleForReading.readDataToEndOfFile()
            if !remErr.isEmpty { errBuffer.append(remErr) }
            errBuffer.flush()

            let exitCode = proc.terminationStatus
            Task { @MainActor [weak self, weak rt] in
                guard let rt else { return }
                rt.process = nil
                rt.rootPID = nil
                rt.stdoutPipe = nil
                rt.stderrPipe = nil
                let manual = rt.manualStopRequested
                rt.manualStopRequested = false
                if manual || exitCode == 0 {
                    rt.status = .stopped
                    rt.appendLog(LocalServiceLogLine(
                        stream: .system,
                        text: manual ? "<<< 服务已停止（退出码 \(exitCode)）" : "<<< 进程已正常退出（退出码 0）"
                    ))
                } else {
                    rt.status = .failed(exitCode: exitCode, message: "进程异常退出（退出码 \(exitCode)）")
                    rt.appendLog(LocalServiceLogLine(
                        stream: .system,
                        text: "<<< 进程异常退出，退出码 \(exitCode)"
                    ))
                }
                rt.flushLogs()
                await self?.onPortsMaybeChanged()
            }
        }

        do {
            try process.run()
            let pid = process.processIdentifier
            rt.process = process
            rt.rootPID = pid
            rt.stdoutPipe = outPipe
            rt.stderrPipe = errPipe
            rt.status = .running(pid: pid, startedAt: startedAt)
            rt.appendLog(LocalServiceLogLine(stream: .system, text: ">>> 进程已启动（Shell PID \(pid)）"))
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                await self?.onPortsMaybeChanged()
            }
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            rt.status = .failed(exitCode: -1, message: error.localizedDescription)
            rt.appendLog(LocalServiceLogLine(stream: .system, text: "[启动失败] \(error.localizedDescription)"))
        }
    }

    public func stop(serviceID: String) async {
        let rt = runtime(for: serviceID)
        guard let pid = rt.rootPID ?? rt.process?.processIdentifier else {
            rt.status = .stopped
            return
        }
        rt.manualStopRequested = true
        rt.status = .stopping(pid: pid)
        rt.appendLog(LocalServiceLogLine(stream: .system, text: ">>> 正在停止服务（PID \(pid) 及子进程）…"))

        let treePIDs = await collectProcessTree(rootPID: pid)
        let targets = treePIDs.isEmpty ? [pid] : treePIDs
        for target in targets {
            _ = PortScanner.terminateProcess(pid: target, force: false)
        }

        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(150))
            if rt.process == nil || rt.process?.isRunning == false {
                break
            }
        }

        if let proc = rt.process, proc.isRunning {
            let remaining = await collectProcessTree(rootPID: pid)
            let forceTargets = remaining.isEmpty ? [pid] : remaining
            for target in forceTargets {
                _ = PortScanner.terminateProcess(pid: target, force: true)
            }
            rt.appendLog(LocalServiceLogLine(stream: .system, text: ">>> 超时未退出，已发送 SIGKILL 强制终止"))
        }

        await onPortsMaybeChanged()
    }

    public func restart(_ config: LocalServiceConfig) async {
        await stop(serviceID: config.id)
        try? await Task.sleep(for: .milliseconds(200))
        await start(config)
    }

    public func killOccupantAndStart(_ config: LocalServiceConfig, occupantPID: Int32) async {
        let rt = runtime(for: config.id)
        rt.appendLog(LocalServiceLogLine(stream: .system, text: ">>> 正在终止占用端口的进程 PID \(occupantPID)…"))
        let res = PortScanner.terminateProcess(pid: occupantPID, force: false)
        if case .failure(let err) = res {
            rt.appendLog(LocalServiceLogLine(stream: .system, text: "[释放端口失败] \(err.localizedDescription)"))
            return
        }
        try? await Task.sleep(for: .milliseconds(500))
        await onPortsMaybeChanged()
        await start(config)
    }

    public func clearLogs(serviceID: String) {
        runtime(for: serviceID).clearLogs()
    }

    /// 应用退出或插件停用时同步清理所有由工作台拉起的本地服务进程树，防止残留孤儿进程。
    public func stopAllServicesSync() {
        let activeRuntimes = runtimes.values.filter { $0.process?.isRunning == true }
        guard !activeRuntimes.isEmpty else { return }
        let psText = runSyncPs()
        for rt in activeRuntimes {
            rt.manualStopRequested = true
            rt.stdoutPipe?.fileHandleForReading.readabilityHandler = nil
            rt.stderrPipe?.fileHandleForReading.readabilityHandler = nil
            if let pid = rt.rootPID ?? rt.process?.processIdentifier {
                let targets = LocalServiceProcessTree.descendantPIDs(of: pid, psOutput: psText)
                for target in (targets.isEmpty ? [pid] : targets) {
                    _ = PortScanner.terminateProcess(pid: target, force: false)
                }
            }
        }
    }

    @concurrent
    private func collectProcessTree(rootPID: Int32) async -> [Int32] {
        guard let res = try? await Shell.run("/bin/ps", ["-eo", "pid=,ppid="], timeout: 5),
              res.status == 0 || !res.stdout.isEmpty else {
            return [rootPID]
        }
        let pids = LocalServiceProcessTree.descendantPIDs(of: rootPID, psOutput: res.stdout)
        return pids.isEmpty ? [rootPID] : pids
    }

    private func runSyncPs() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-eo", "pid=,ppid="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return ""
        }
    }
}
