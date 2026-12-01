import Foundation
import IronBowlKit

/// HTTP 请求方法。
public nonisolated enum HTTPReplayMethod: String, Codable, Sendable, CaseIterable, Identifiable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
    case head = "HEAD"
    case options = "OPTIONS"

    public var id: String { rawValue }
}

/// HTTP 请求头键值对。
public nonisolated struct HTTPHeaderEntry: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var value: String
    public var isEnabled: Bool

    public init(id: String = UUID().uuidString, name: String, value: String, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.value = value
        self.isEnabled = isEnabled
    }
}

/// 环境变量替换项（`{{key}}`）。
public nonisolated struct HTTPEnvVariable: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var key: String
    public var value: String
    public var isEnabled: Bool

    public init(id: String = UUID().uuidString, key: String, value: String, isEnabled: Bool = true) {
        self.id = id
        self.key = key
        self.value = value
        self.isEnabled = isEnabled
    }
}

/// HTTP 重放请求模型。
public nonisolated struct HTTPReplayRequest: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var method: HTTPReplayMethod
    public var urlString: String
    public var headers: [HTTPHeaderEntry]
    public var body: String
    public var timeoutSeconds: Int
    public var followRedirects: Bool
    public var allowInsecureTLS: Bool
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String = "",
        method: HTTPReplayMethod = .get,
        urlString: String = "",
        headers: [HTTPHeaderEntry] = [],
        body: String = "",
        timeoutSeconds: Int = 30,
        followRedirects: Bool = true,
        allowInsecureTLS: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.method = method
        self.urlString = urlString
        self.headers = headers
        self.body = body
        self.timeoutSeconds = max(1, min(300, timeoutSeconds))
        self.followRedirects = followRedirects
        self.allowInsecureTLS = allowInsecureTLS
        self.updatedAt = updatedAt
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let url = URL(string: urlString), let host = url.host {
            let path = url.path.isEmpty ? "/" : url.path
            return "\(method.rawValue) \(host)\(path)"
        }
        return urlString.isEmpty ? "未命名请求" : "\(method.rawValue) \(urlString)"
    }
}

/// HTTP 重放响应结果。
public nonisolated struct HTTPReplayResponse: Codable, Sendable, Equatable, Hashable {
    public let statusCode: Int
    public let statusText: String
    public let headers: [HTTPHeaderEntry]
    public let bodyText: String
    public let prettyJSONBody: String?
    public let byteCount: Int
    public let durationMs: Int
    public let finalURL: String
    public let receivedAt: Date

    public var preferredBodyText: String {
        prettyJSONBody ?? bodyText
    }

    public var isSuccessStatus: Bool {
        (200..<300).contains(statusCode)
    }
}

/// 最近一次 HTTP 重放历史记录。
public nonisolated struct HTTPReplayHistoryItem: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var request: HTTPReplayRequest
    public var statusCode: Int?
    public var durationMs: Int?
    public var errorMessage: String?
    public var executedAt: Date

    public init(
        id: String = UUID().uuidString,
        request: HTTPReplayRequest,
        statusCode: Int? = nil,
        durationMs: Int? = nil,
        errorMessage: String? = nil,
        executedAt: Date = Date()
    ) {
        self.id = id
        self.request = request
        self.statusCode = statusCode
        self.durationMs = durationMs
        self.errorMessage = errorMessage
        self.executedAt = executedAt
    }
}

public nonisolated enum CurlParseError: LocalizedError, Sendable, Equatable {
    case emptyInput
    case unterminatedQuote
    case missingURL
    case invalidURL(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput: "输入内容为空，无法解析 cURL。"
        case .unterminatedQuote: "cURL 命令中存在未闭合的引号。"
        case .missingURL: "未在命令中找到有效的 http/https 请求地址。"
        case .invalidURL(let url): "无法识别为合法 URL：\(url)"
        }
    }
}

/// 离线 cURL 解析与格式化工具（兼容 Chrome/Safari/Postman 导出的多行、`$''` 与续行格式）。
public nonisolated enum CurlParser {
    public static func tokenize(_ raw: String) -> Result<[String], CurlParseError> {
        var input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return .failure(.emptyInput) }
        if input.hasPrefix("$ ") {
            input = String(input.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 先合并行尾反斜杠续行（\\\r\n 或 \\\n）
        input = input
            .replacingOccurrences(of: "\\\r\n", with: " ")
            .replacingOccurrences(of: "\\\n", with: " ")

        var tokens: [String] = []
        var current = ""
        var hasToken = false
        var i = input.startIndex

        while i < input.endIndex {
            let ch = input[i]

            if ch.isWhitespace {
                if hasToken {
                    tokens.append(current)
                    current = ""
                    hasToken = false
                }
                i = input.index(after: i)
                continue
            }

            // ANSI-C 引号 $'...'
            if ch == "$" {
                let next = input.index(after: i)
                if next < input.endIndex && input[next] == "'" {
                    hasToken = true
                    i = input.index(after: next)
                    var closed = false
                    while i < input.endIndex {
                        let c = input[i]
                        if c == "'" {
                            closed = true
                            i = input.index(after: i)
                            break
                        }
                        if c == "\\" {
                            let escIdx = input.index(after: i)
                            if escIdx < input.endIndex {
                                let esc = input[escIdx]
                                switch esc {
                                case "n": current.append("\n")
                                case "r": current.append("\r")
                                case "t": current.append("\t")
                                case "\\": current.append("\\")
                                case "'": current.append("'")
                                case "\"": current.append("\"")
                                case "x":
                                    let h1 = input.index(after: escIdx)
                                    let h2 = h1 < input.endIndex ? input.index(after: h1) : h1
                                    if h2 < input.endIndex,
                                       let byte = UInt8(input[h1...h2], radix: 16),
                                       let scalar = UnicodeScalar(Int(byte)) {
                                        current.append(Character(scalar))
                                        i = input.index(after: h2)
                                        continue
                                    }
                                    current.append("x")
                                default:
                                    current.append(esc)
                                }
                                i = input.index(after: escIdx)
                                continue
                            }
                        }
                        current.append(c)
                        i = input.index(after: i)
                    }
                    guard closed else { return .failure(.unterminatedQuote) }
                    continue
                }
            }

            if ch == "'" {
                hasToken = true
                i = input.index(after: i)
                var closed = false
                while i < input.endIndex {
                    let c = input[i]
                    if c == "'" {
                        closed = true
                        i = input.index(after: i)
                        break
                    }
                    current.append(c)
                    i = input.index(after: i)
                }
                guard closed else { return .failure(.unterminatedQuote) }
                continue
            }

            if ch == "\"" {
                hasToken = true
                i = input.index(after: i)
                var closed = false
                while i < input.endIndex {
                    let c = input[i]
                    if c == "\"" {
                        closed = true
                        i = input.index(after: i)
                        break
                    }
                    if c == "\\" {
                        let escIdx = input.index(after: i)
                        if escIdx < input.endIndex {
                            let esc = input[escIdx]
                            if esc == "\"" || esc == "\\" || esc == "$" || esc == "`" {
                                current.append(esc)
                            } else {
                                current.append("\\")
                                current.append(esc)
                            }
                            i = input.index(after: escIdx)
                            continue
                        }
                    }
                    current.append(c)
                    i = input.index(after: i)
                }
                guard closed else { return .failure(.unterminatedQuote) }
                continue
            }

            if ch == "\\" {
                hasToken = true
                let escIdx = input.index(after: i)
                if escIdx < input.endIndex {
                    current.append(input[escIdx])
                    i = input.index(after: escIdx)
                } else {
                    i = escIdx
                }
                continue
            }

            hasToken = true
            current.append(ch)
            i = input.index(after: i)
        }

        if hasToken {
            tokens.append(current)
        }
        return .success(tokens)
    }

    public static func parse(_ raw: String) -> Result<HTTPReplayRequest, CurlParseError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyInput) }

        // 兼容直接粘贴纯 URL
        if !trimmed.contains(where: \.isWhitespace),
           (trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://")),
           URL(string: trimmed) != nil {
            return .success(HTTPReplayRequest(method: .get, urlString: trimmed))
        }

        let tokens: [String]
        switch tokenize(trimmed) {
        case .success(let t): tokens = t
        case .failure(let err): return .failure(err)
        }
        guard !tokens.isEmpty else { return .failure(.emptyInput) }

        var idx = 0
        if tokens[0].lowercased() == "curl" || tokens[0].hasSuffix("/curl") {
            idx = 1
        }

        var explicitMethod: HTTPReplayMethod?
        var urlString: String?
        var headers: [HTTPHeaderEntry] = []
        var cookies: [String] = []
        var dataParts: [String] = []
        var forceGet = false
        var insecureTLS = false
        var followRedirects = true
        var timeoutSeconds = 30

        func nextValue() -> String? {
            guard idx + 1 < tokens.count else { return nil }
            idx += 1
            return tokens[idx]
        }

        func appendHeader(_ rawHeader: String) {
            guard let colon = rawHeader.firstIndex(of: ":") else { return }
            let name = String(rawHeader[..<colon]).trimmingCharacters(in: .whitespaces)
            let val = String(rawHeader[rawHeader.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            headers.append(HTTPHeaderEntry(name: name, value: val))
        }

        func setDefaultHeaderIfMissing(name: String, value: String) {
            if !headers.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                headers.append(HTTPHeaderEntry(name: name, value: value))
            }
        }

        while idx < tokens.count {
            let arg = tokens[idx]

            switch arg {
            case "-X", "--request":
                if let m = nextValue()?.uppercased(), let parsed = HTTPReplayMethod(rawValue: m) {
                    explicitMethod = parsed
                }
            case "-H", "--header":
                if let h = nextValue() {
                    appendHeader(h)
                }
            case "-b", "--cookie":
                if let c = nextValue(), !c.isEmpty {
                    cookies.append(c)
                }
            case "-A", "--user-agent":
                if let ua = nextValue(), !ua.isEmpty {
                    setDefaultHeaderIfMissing(name: "User-Agent", value: ua)
                }
            case "-e", "--referer":
                if let ref = nextValue(), !ref.isEmpty {
                    setDefaultHeaderIfMissing(name: "Referer", value: ref)
                }
            case "-u", "--user":
                if let cred = nextValue() {
                    let b64 = Data(cred.utf8).base64EncodedString()
                    setDefaultHeaderIfMissing(name: "Authorization", value: "Basic \(b64)")
                }
            case "-d", "--data", "--data-raw", "--data-binary", "--data-ascii", "--data-urlencode":
                if let d = nextValue() {
                    dataParts.append(d)
                }
            case "--json":
                if let j = nextValue() {
                    dataParts.append(j)
                    setDefaultHeaderIfMissing(name: "Content-Type", value: "application/json")
                    setDefaultHeaderIfMissing(name: "Accept", value: "application/json")
                }
            case "-G", "--get":
                forceGet = true
            case "-I", "--head":
                explicitMethod = .head
            case "-k", "--insecure":
                insecureTLS = true
            case "-L", "--location":
                followRedirects = true
            case "--max-time", "-m":
                if let rawSec = nextValue(), let sec = Int(rawSec), sec > 0 {
                    timeoutSeconds = min(300, max(1, sec))
                }
            case "--url":
                if let u = nextValue() {
                    urlString = u
                }
            case "--compressed", "-s", "--silent", "-S", "--show-error", "-i", "--include", "-v", "--verbose":
                break
            default:
                if arg.hasPrefix("-X"), arg.count > 2 {
                    let m = String(arg.dropFirst(2)).uppercased()
                    if let parsed = HTTPReplayMethod(rawValue: m) {
                        explicitMethod = parsed
                    }
                } else if arg.hasPrefix("--request=") {
                    let m = String(arg.dropFirst("--request=".count)).uppercased()
                    if let parsed = HTTPReplayMethod(rawValue: m) {
                        explicitMethod = parsed
                    }
                } else if arg.hasPrefix("--url=") {
                    urlString = String(arg.dropFirst("--url=".count))
                } else if arg.hasPrefix("-") {
                    // 未知带参数的常规长/短参数做保守处理：仅当后面紧跟非 URL 值时不抢占 URL
                    break
                } else if urlString == nil {
                    urlString = arg
                }
            }

            idx += 1
        }

        if !cookies.isEmpty {
            let cookieValue = cookies.joined(separator: "; ")
            if let existingIdx = headers.firstIndex(where: { $0.name.caseInsensitiveCompare("Cookie") == .orderedSame }) {
                headers[existingIdx].value = headers[existingIdx].value + "; " + cookieValue
            } else {
                headers.append(HTTPHeaderEntry(name: "Cookie", value: cookieValue))
            }
        }

        guard var finalURL = urlString?.trimmingCharacters(in: .whitespacesAndNewlines), !finalURL.isEmpty else {
            return .failure(.missingURL)
        }
        if !finalURL.contains("://") {
            finalURL = "https://\(finalURL)"
        }
        guard let parsedURL = URL(string: finalURL), parsedURL.scheme != nil else {
            return .failure(.invalidURL(finalURL))
        }

        var body = dataParts.joined(separator: "&")
        let method: HTTPReplayMethod
        if forceGet {
            method = .get
            if !body.isEmpty {
                let sep = finalURL.contains("?") ? "&" : "?"
                finalURL += sep + body
                body = ""
            }
        } else if let explicitMethod {
            method = explicitMethod
        } else if !body.isEmpty {
            method = .post
        } else {
            method = .get
        }

        return .success(HTTPReplayRequest(
            method: method,
            urlString: finalURL,
            headers: headers,
            body: body,
            timeoutSeconds: timeoutSeconds,
            followRedirects: followRedirects,
            allowInsecureTLS: insecureTLS
        ))
    }

    /// 将当前请求格式化为多行 cURL 命令。
    public static func format(_ request: HTTPReplayRequest) -> String {
        var lines: [String] = []
        let url = request.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("curl -X \(request.method.rawValue) \(shellQuote(url))")
        for header in request.headers where header.isEnabled {
            let name = header.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            lines.append("  -H \(shellQuote("\(name): \(header.value)"))")
        }
        if !request.body.isEmpty && request.method != .get && request.method != .head {
            lines.append("  --data-raw \(shellQuote(request.body))")
        }
        if request.allowInsecureTLS {
            lines.append("  -k")
        }
        if !request.followRedirects {
            lines.append("  --max-redirs 0")
        }
        return lines.joined(separator: " \\\n")
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public nonisolated enum HTTPReplayError: LocalizedError, Sendable {
    case invalidURL(String)
    case nonHTTPResponse

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url): "无效的请求地址：\(url)"
        case .nonHTTPResponse: "收到非 HTTP 协议响应。"
        }
    }
}

/// 轻量 HTTP 重放执行器（使用隔离的 ephemeral 会话，不污染主工作台登录态）。
public nonisolated enum HTTPReplayEngine {
    public static func resolveVariables(in text: String, variables: [HTTPEnvVariable]) -> String {
        var output = text
        for variable in variables where variable.isEnabled {
            let key = variable.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            output = output.replacingOccurrences(of: "{{\(key)}}", with: variable.value)
        }
        return output
    }

    @concurrent
    public static func send(
        _ request: HTTPReplayRequest,
        variables: [HTTPEnvVariable] = []
    ) async throws -> HTTPReplayResponse {
        let resolvedURLText = resolveVariables(in: request.urlString, variables: variables)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: resolvedURLText),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw HTTPReplayError.invalidURL(resolvedURLText)
        }

        var urlRequest = URLRequest(url: url, timeoutInterval: TimeInterval(max(1, request.timeoutSeconds)))
        urlRequest.httpMethod = request.method.rawValue
        for header in request.headers where header.isEnabled {
            let name = header.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let val = resolveVariables(in: header.value, variables: variables)
            urlRequest.setValue(val, forHTTPHeaderField: name)
        }

        if request.method != .get && request.method != .head && !request.body.isEmpty {
            let resolvedBody = resolveVariables(in: request.body, variables: variables)
            urlRequest.httpBody = resolvedBody.data(using: .utf8)
        }

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = ReplaySessionDelegate(
            followRedirects: request.followRedirects,
            allowInsecureTLS: request.allowInsecureTLS
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let start = Date()
        let (data, response) = try await session.data(for: urlRequest)
        let durationMs = max(1, Int((Date().timeIntervalSince(start) * 1000).rounded()))

        guard let http = response as? HTTPURLResponse else {
            throw HTTPReplayError.nonHTTPResponse
        }

        let headerEntries: [HTTPHeaderEntry] = http.allHeaderFields
            .map { key, value in
                HTTPHeaderEntry(name: String(describing: key), value: String(describing: value))
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let bodyText = String(data: data, encoding: .utf8)
            ?? "[\(data.count) bytes binary data]"
        let prettyJSON = formatJSON(data: data)
        let statusText = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)

        return HTTPReplayResponse(
            statusCode: http.statusCode,
            statusText: statusText.isEmpty ? "HTTP \(http.statusCode)" : statusText,
            headers: headerEntries,
            bodyText: bodyText,
            prettyJSONBody: prettyJSON,
            byteCount: data.count,
            durationMs: durationMs,
            finalURL: http.url?.absoluteString ?? resolvedURLText,
            receivedAt: Date()
        )
    }

    public static func formatJSONString(_ raw: String) -> String? {
        guard let data = raw.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8) else {
            return nil
        }
        return formatJSON(data: data)
    }

    private static func formatJSON(data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let out = try? JSONSerialization.data(
                withJSONObject: obj,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
              ) else {
            return nil
        }
        return String(decoding: out, as: UTF8.self)
    }
}

private nonisolated final class ReplaySessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let followRedirects: Bool
    private let allowInsecureTLS: Bool

    init(followRedirects: Bool, allowInsecureTLS: Bool) {
        self.followRedirects = followRedirects
        self.allowInsecureTLS = allowInsecureTLS
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(followRedirects ? request : nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if allowInsecureTLS,
           challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }
}
