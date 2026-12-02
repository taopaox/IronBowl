import Darwin
import Foundation
import IronBowlKit

/// Hosts 环境分组配置，持久化于 `devtools.hostsProfiles`。
public nonisolated struct HostsProfile: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var content: String
    public var isEnabled: Bool
    public var notes: String
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        content: String = "",
        isEnabled: Bool = false,
        notes: String = "",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.content = content
        self.isEnabled = isEnabled
        self.notes = notes
        self.updatedAt = updatedAt
    }
}

/// 单条解析后的 Hosts 映射。
public nonisolated struct HostsEntry: Sendable, Equatable, Hashable {
    public let ip: String
    public let domains: [String]
    public let lineNumber: Int
    public let profileID: String
    public let profileName: String

    public init(
        ip: String,
        domains: [String],
        lineNumber: Int,
        profileID: String = "",
        profileName: String = ""
    ) {
        self.ip = ip
        self.domains = domains
        self.lineNumber = lineNumber
        self.profileID = profileID
        self.profileName = profileName
    }
}

/// Hosts 格式校验错误。
public nonisolated struct HostsValidationIssue: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let lineNumber: Int
    public let message: String

    public init(lineNumber: Int, message: String) {
        self.id = "\(lineNumber):\(message)"
        self.lineNumber = lineNumber
        self.message = message
    }
}

/// 跨分组同域名指向不同 IP 的冲突详情。
public nonisolated struct HostsDomainConflict: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let domain: String
    public let assignments: [(profileName: String, ip: String)]

    public init(domain: String, assignments: [(profileName: String, ip: String)]) {
        self.id = domain
        self.domain = domain
        self.assignments = assignments
    }

    public static func == (lhs: HostsDomainConflict, rhs: HostsDomainConflict) -> Bool {
        lhs.domain == rhs.domain
            && lhs.assignments.count == rhs.assignments.count
            && zip(lhs.assignments, rhs.assignments).allSatisfy {
                $0.profileName == $1.profileName && $0.ip == $1.ip
            }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(domain)
        for item in assignments {
            hasher.combine(item.profileName)
            hasher.combine(item.ip)
        }
    }
}

/// 非破坏性 Hosts 文件解析、校验、冲突检查与托管块合并纯函数。
public nonisolated enum HostsFileProcessor {
    public static let startMarker = "# >>> IronBowl Hosts Managed Start >>>"
    public static let endMarker = "# <<< IronBowl Hosts Managed End <<<"

    public static func isValidIPAddress(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // 支持 IPv6 作用域后缀（如 fe80::1%lo0）
        let base = trimmed.split(separator: "%", maxSplits: 1).first.map(String.init) ?? trimmed

        var v4 = in_addr()
        if base.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            return true
        }
        var v6 = in6_addr()
        if base.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            return true
        }
        return false
    }

    public static func parseEntries(
        from content: String,
        profileID: String = "",
        profileName: String = ""
    ) -> (entries: [HostsEntry], issues: [HostsValidationIssue]) {
        var entries: [HostsEntry] = []
        var issues: [HostsValidationIssue] = []

        let lines = content.components(separatedBy: .newlines)
        for (idx, rawLine) in lines.enumerated() {
            let lineNumber = idx + 1
            let noComment = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
                .map(String.init) ?? ""
            let trimmed = noComment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 2 else {
                issues.append(HostsValidationIssue(lineNumber: lineNumber, message: "第 \(lineNumber) 行缺少域名映射目标"))
                continue
            }

            let ip = tokens[0]
            guard isValidIPAddress(ip) else {
                issues.append(HostsValidationIssue(lineNumber: lineNumber, message: "第 \(lineNumber) 行 IP 地址格式无效：\(ip)"))
                continue
            }

            let domains = Array(tokens.dropFirst())
            let invalidDomain = domains.first { domain in
                domain.contains("://") || domain.contains("/") || domain.isEmpty
            }
            if let invalidDomain {
                issues.append(HostsValidationIssue(lineNumber: lineNumber, message: "第 \(lineNumber) 行域名不能包含协议或路径：\(invalidDomain)"))
                continue
            }

            entries.append(HostsEntry(
                ip: ip,
                domains: domains,
                lineNumber: lineNumber,
                profileID: profileID,
                profileName: profileName
            ))
        }

        return (entries, issues)
    }

    /// 检查多个已启用分组之间是否存在「同一域名对应多个不同 IP」的冲突。
    public static func detectConflicts(in profiles: [HostsProfile]) -> [HostsDomainConflict] {
        var recordsByDomain: [String: [(profileName: String, ip: String)]] = [:]
        var orderedDomains: [String] = []

        for profile in profiles where profile.isEnabled {
            let parsed = parseEntries(from: profile.content, profileID: profile.id, profileName: profile.name)
            for entry in parsed.entries {
                for domain in entry.domains {
                    let lower = domain.lowercased()
                    if recordsByDomain[lower] == nil {
                        orderedDomains.append(lower)
                    }
                    recordsByDomain[lower, default: []].append((profileName: profile.name, ip: entry.ip))
                }
            }
        }

        var conflicts: [HostsDomainConflict] = []
        for domain in orderedDomains {
            guard let list = recordsByDomain[domain] else { continue }
            let uniqueIPs = Set(list.map(\.ip))
            if uniqueIPs.count > 1 {
                conflicts.append(HostsDomainConflict(domain: domain, assignments: list))
            }
        }
        return conflicts
    }

    public static func buildManagedBlock(profiles: [HostsProfile]) -> String {
        let enabled = profiles.filter { $0.isEnabled }
        var sections: [String] = []
        for profile in enabled {
            let trimmedBody = profile.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBody.isEmpty else { continue }
            let cleanName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let header = cleanName.isEmpty ? "# [未命名分组]" : "# [\(cleanName)]"
            sections.append("\(header)\n\(trimmedBody)")
        }
        guard !sections.isEmpty else { return "" }
        return ([startMarker] + sections + [endMarker]).joined(separator: "\n")
    }

    public static func extractManagedBlock(from systemContent: String) -> String? {
        let normalized = systemContent.replacingOccurrences(of: "\r\n", with: "\n")
        guard let startRange = normalized.range(of: startMarker),
              let endRange = normalized.range(of: endMarker, range: startRange.upperBound..<normalized.endIndex) else {
            return nil
        }
        return String(normalized[startRange.lowerBound..<endRange.upperBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 将启用分组的托管块非破坏性地合并进 `/etc/hosts` 内容。
    public static func merge(systemContent: String, profiles: [HostsProfile]) -> String {
        let normalizedSystem = systemContent.replacingOccurrences(of: "\r\n", with: "\n")
        let managedBlock = buildManagedBlock(profiles: profiles)

        let baseContent: String
        if let startRange = normalizedSystem.range(of: startMarker),
           let endRange = normalizedSystem.range(of: endMarker, range: startRange.upperBound..<normalizedSystem.endIndex) {
            let before = String(normalizedSystem[..<startRange.lowerBound])
                .replacingOccurrences(of: #"\n+$"#, with: "", options: .regularExpression)
            let after = String(normalizedSystem[endRange.upperBound...])
                .replacingOccurrences(of: #"^\n+"#, with: "", options: .regularExpression)

            if before.isEmpty && after.isEmpty {
                baseContent = ""
            } else if before.isEmpty {
                baseContent = after
            } else if after.isEmpty {
                baseContent = before
            } else {
                baseContent = before + "\n\n" + after
            }
        } else {
            baseContent = normalizedSystem.replacingOccurrences(of: #"\n+$"#, with: "", options: .regularExpression)
        }

        if managedBlock.isEmpty {
            return baseContent.isEmpty ? "" : baseContent + "\n"
        }
        if baseContent.isEmpty {
            return managedBlock + "\n"
        }
        return baseContent + "\n\n" + managedBlock + "\n"
    }
}

public nonisolated enum HostsApplyError: LocalizedError, Sendable, Equatable {
    case readFailed(String)
    case userCancelled
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .readFailed(let msg): "读取系统 /etc/hosts 失败：\(msg)"
        case .userCancelled: "已取消管理员授权，系统 /etc/hosts 未作修改。"
        case .writeFailed(let msg): "写入系统 /etc/hosts 失败：\(msg)"
        }
    }
}

/// 系统 `/etc/hosts` 备份、管理员安全写入与 DNS 缓存刷新器。
public nonisolated enum HostsSystemWriter {
    public static let systemHostsPath = "/etc/hosts"

    public static func readSystemHosts(path: String = systemHostsPath) throws -> String {
        do {
            return try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw HostsApplyError.readFailed(error.localizedDescription)
        }
    }

    @concurrent
    public static func applyToSystem(mergedContent: String) async -> Result<Void, HostsApplyError> {
        let fm = FileManager.default
        let backupDir = AppPaths.supportDirectory.appending(path: "hosts-backups", directoryHint: .isDirectory)
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)

        if let currentSystem = try? String(contentsOfFile: systemHostsPath, encoding: .utf8) {
            let originalBackup = backupDir.appending(path: "hosts-original.bak")
            if !fm.fileExists(atPath: originalBackup.path) {
                try? currentSystem.write(to: originalBackup, atomically: true, encoding: .utf8)
            }
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyyMMdd-HHmmss"
            let snapshotURL = backupDir.appending(path: "hosts-\(fmt.string(from: Date())).bak")
            try? currentSystem.write(to: snapshotURL, atomically: true, encoding: .utf8)
            pruneSnapshotBackups(in: backupDir, keep: 5)
        }

        let tmpURL = fm.temporaryDirectory.appending(path: "ironbowl-hosts-\(UUID().uuidString).tmp")
        do {
            try mergedContent.write(to: tmpURL, atomically: true, encoding: .utf8)
        } catch {
            return .failure(.writeFailed(error.localizedDescription))
        }
        defer { try? fm.removeItem(at: tmpURL) }

        let escapedTmp = tmpURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let shellCmd = "install -m 644 -o root -g wheel '\(escapedTmp)' /etc/hosts && dscacheutil -flushcache && (killall -HUP mDNSResponder || true)"
        let appleScriptEscaped = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(appleScriptEscaped)\" with administrator privileges"

        do {
            let res = try await Shell.run("/usr/bin/osascript", ["-e", script], timeout: 120)
            if res.status == 0 {
                return .success(())
            }
            let errText = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if errText.localizedCaseInsensitiveContains("User canceled") || errText.contains("-128") {
                return .failure(.userCancelled)
            }
            return .failure(.writeFailed(errText.isEmpty ? "osascript 退出码 \(res.status)" : errText))
        } catch {
            return .failure(.writeFailed(error.localizedDescription))
        }
    }

    private static func pruneSnapshotBackups(in dir: URL, keep: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let snapshots = files
            .filter { $0.lastPathComponent.hasPrefix("hosts-") && $0.lastPathComponent != "hosts-original.bak" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        if snapshots.count > keep {
            for old in snapshots.dropFirst(keep) {
                try? fm.removeItem(at: old)
            }
        }
    }
}
