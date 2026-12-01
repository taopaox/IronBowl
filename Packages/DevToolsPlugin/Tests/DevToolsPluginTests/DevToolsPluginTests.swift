import Foundation
import Testing
@testable import DevToolsPlugin

@Test func parsesLsofOutputAndPsCommandsAccurately() {
    let lsofOutput = """
    p1234
    cnode
    Lalice
    n127.0.0.1:3000
    n[::1]:3000
    p5678
    cjava
    Lbob
    n*:8080
    """
    let psOutput = """
     1234 node /Users/alice/app/server.js --port 3000
     5678 /usr/bin/java -jar demo.jar
    """
    let psMap = PortScanner.parsePsOutput(psOutput)
    let items = PortScanner.parseLsofOutput(lsofOutput, psCommands: psMap)

    #expect(items.count == 3)
    #expect(items[0].port == 3000)
    #expect(items[0].pid == 1234)
    #expect(items[0].processName == "node")
    #expect(items[0].commandLine.contains("server.js"))
    #expect(items[2].port == 8080)
    #expect(items[2].bindAddress == "*")

    // 安全拦截 PID <= 1 与自身进程
    if case .failure(.protectedProcess) = PortScanner.terminateProcess(pid: 1) {
    } else {
        Issue.record("预期拒绝 PID 1")
    }
    let selfPID = ProcessInfo.processInfo.processIdentifier
    if case .failure(.protectedProcess) = PortScanner.terminateProcess(pid: selfPID) {
    } else {
        Issue.record("预期拒绝自身进程 PID")
    }
}

@Test func parsesLsofCwdOutputAndMatchesDevDirectoriesAccurately() throws {
    let lsofOutput = """
    p18920
    cnode
    Lalice
    n127.0.0.1:5173
    p39035
    cadb
    Lalice
    n127.0.0.1:5037
    p3707
    credis-server
    Lalice
    n127.0.0.1:6379
    p40100
    cjava
    Lalice
    n*:8080
    """
    let cwdOutput = """
    p18920
    fcwd
    n/Users/alice/huanwei/huanost/huanost-web/apps/student-pc
    p39035
    fcwd
    n/Users/alice/huanwei-backup/tools
    p3707
    fcwd
    n/opt/homebrew/var/db/redis
    p40100
    fcwd
    n/
    """
    let psOutput = """
     18920 node /Users/alice/huanwei/huanost/huanost-web/apps/student-pc/node_modules/.bin/vite --port 5173
     39035 adb -L tcp:5037 fork-server server --reply-fd 4
     3707 /opt/homebrew/opt/redis/bin/redis-server 127.0.0.1:6379
     40100 /usr/bin/java -jar /Users/alice/huanwei/backend/orders/target/orders.jar --server.port=8080
    """

    let cwds = PortScanner.parseLsofCwdOutput(cwdOutput)
    #expect(cwds[18920] == "/Users/alice/huanwei/huanost/huanost-web/apps/student-pc")
    #expect(cwds[3707] == "/opt/homebrew/var/db/redis")

    let items = PortScanner.parseLsofOutput(
        lsofOutput,
        psCommands: PortScanner.parsePsOutput(psOutput),
        workingDirectories: cwds
    )
    #expect(items.count == 4)

    let devDirs = [
        "/",
        NSHomeDirectory(),
        "/Users/alice/huanwei/",
        "/Users/alice/huanwei/huanost",
    ]
    let partition = PortDirectoryMatcher.partition(items, devDirectories: devDirs)

    // 18920 应命中更具体的嵌套根目录 /Users/alice/huanwei/huanost
    // 40100 虽 cwd 为 /，但命令行命中 /Users/alice/huanwei/backend/orders/target/orders.jar 并裁剪到项目目录
    // 39035 cwd 为 /Users/alice/huanwei-backup/tools（前缀相似但非子目录），不能误命中
    // 3707 为 redis，归入其他端口
    #expect(partition.devDirectoryItems.count == 2)
    #expect(partition.otherItems.count == 2)

    let firstDev = try #require(partition.devDirectoryItems.first { $0.item.pid == 18920 })
    #expect(firstDev.directoryMatch?.rootDirectory == "/Users/alice/huanwei/huanost")
    #expect(firstDev.directoryMatch?.projectLabel == "huanost-web/apps/student-pc")
    #expect(firstDev.directoryMatch?.basis == .workingDirectory)

    let secondDev = try #require(partition.devDirectoryItems.first { $0.item.pid == 40100 })
    #expect(secondDev.directoryMatch?.rootDirectory == "/Users/alice/huanwei")
    #expect(secondDev.directoryMatch?.matchedDirectory == "/Users/alice/huanwei/backend/orders")
    #expect(secondDev.directoryMatch?.projectLabel == "backend/orders")
    #expect(secondDev.directoryMatch?.basis == .commandLine)

    // 验证按 projectLabel 排序：backend/orders < huanost-web/apps/student-pc
    #expect(partition.devDirectoryItems.map(\.item.pid) == [40100, 18920])
    #expect(partition.otherItems.map(\.item.pid) == [39035, 3707])

    // 验证过宽路径拦截
    #expect(!PortDirectoryMatcher.isUsableRootDirectory("/"))
    #expect(!PortDirectoryMatcher.isUsableRootDirectory(PortDirectoryMatcher.normalizePath(NSHomeDirectory())))
}

@Test func devConvertersHandleTimestampJWTCodecHashAndDiff() throws {
    // 1. 时间戳
    let tsSec = try #require(DevConverters.parseTimestamp("1700000000"))
    #expect(tsSec.unitLabel == "秒 (s)")
    #expect(tsSec.milliseconds == 1_700_000_000_000)

    let tsMs = try #require(DevConverters.parseTimestamp("1700000000123"))
    #expect(tsMs.unitLabel == "毫秒 (ms)")
    #expect(tsMs.seconds == 1_700_000_000)

    // 2. JWT Base64URL 解码与过期判定
    // Header: {"alg":"HS256","typ":"JWT"} -> eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9
    // Payload: {"sub":"42","exp":1700000000} -> eyJzdWIiOiI0MiIsImV4cCI6MTcwMDAwMDAwMH0
    let jwt = "Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiI0MiIsImV4cCI6MTcwMDAwMDAwMH0.sig"
    let decoded = try #require(DevConverters.decodeJWT(jwt, now: Date(timeIntervalSince1970: 1_700_003_600)))
    #expect(decoded.headerJSON.contains("HS256"))
    #expect(decoded.payloadJSON.contains("\"sub\" : \"42\""))
    #expect(decoded.isExpired == true)

    // 3. 编解码与摘要
    let encoded = DevConverters.base64Encode("饭碗 IronBowl")
    #expect(DevConverters.base64Decode(encoded) == "饭碗 IronBowl")
    let escaped = DevConverters.unicodeEscape("饭碗")
    #expect(escaped == "\\u996D\\u7897")
    #expect(DevConverters.unicodeUnescape(escaped) == "饭碗")
    #expect(DevConverters.sha256("abc").count == 64)
    #expect(DevConverters.md5("abc") == "900150983cd24fb0d6963f7d28e17f72")

    // 4. JSON 美化 Diff
    let diff = DevConverters.computeLineDiff(
        left: #"{"b":2,"a":1}"#,
        right: #"{"a":1,"b":3}"#,
        prettyJSON: true
    )
    #expect(diff.contains { $0.kind == .removed && $0.text.contains("2") })
    #expect(diff.contains { $0.kind == .added && $0.text.contains("3") })
}

@Test func devConvertersLineDiffTrimsPrefixSuffixAndLargeFallback() {
    let left = (["h1", "h2", "old-mid-1", "old-mid-2", "t1", "t2"]).joined(separator: "\n")
    let right = (["h1", "h2", "new-mid", "t1", "t2"]).joined(separator: "\n")
    let diff = DevConverters.computeLineDiff(left: left, right: right)

    #expect(diff.map(\.kind) == [.unchanged, .unchanged, .removed, .removed, .added, .unchanged, .unchanged])
    #expect(diff[0].leftLineNumber == 1 && diff[0].rightLineNumber == 1)
    #expect(diff[1].leftLineNumber == 2 && diff[1].rightLineNumber == 2)
    #expect(diff[5].leftLineNumber == 5 && diff[5].rightLineNumber == 4 && diff[5].text == "t1")
    #expect(diff[6].leftLineNumber == 6 && diff[6].rightLineNumber == 5 && diff[6].text == "t2")

    // 超出 LCS DP 阈值（n * m > 1_500_000）时平稳退化为线性输出且保持行号精确
    let largeLeft = (0..<1300).map { "L\($0)" }.joined(separator: "\n")
    let largeRight = (0..<1300).map { "R\($0)" }.joined(separator: "\n")
    let largeDiff = DevConverters.computeLineDiff(left: largeLeft, right: largeRight)
    #expect(largeDiff.count == 2600)
    #expect(largeDiff.first?.kind == .removed && largeDiff.first?.leftLineNumber == 1)
    #expect(largeDiff.last?.kind == .added && largeDiff.last?.rightLineNumber == 1300)
}

@Test func localServiceEnvProcessTreeStripANSIAndProjectDetector() throws {
    // 1. parsedEnvironment 支持注释、export 前缀、等号与引号
    let config = LocalServiceConfig(
        name: "API",
        workingDirectory: "/tmp/api",
        command: "pnpm dev",
        expectedPort: 3000,
        envText: """
        # database
        PORT=3000
        export NODE_ENV="development"
        TOKEN='abc=123=='
        EMPTY=
        """
    )
    let env = config.parsedEnvironment()
    #expect(env["PORT"] == "3000")
    #expect(env["NODE_ENV"] == "development")
    #expect(env["TOKEN"] == "abc=123==")
    #expect(env["EMPTY"] == "")
    #expect(env.count == 4)

    // 2. descendantPIDs 按先子后父顺序返回后代进程，并拦截 PID <= 1 与自身
    let psOutput = """
      100   1
      200 100
      201 100
      300 200
      999   1
    """
    let tree = LocalServiceProcessTree.descendantPIDs(of: 100, psOutput: psOutput, selfPID: 999)
    #expect(tree == [300, 200, 201, 100])
    #expect(LocalServiceProcessTree.descendantPIDs(of: 1, psOutput: psOutput, selfPID: 999).isEmpty)
    #expect(LocalServiceProcessTree.descendantPIDs(of: 999, psOutput: psOutput, selfPID: 999).isEmpty)

    // 3. stripANSI 清除控制序列
    let rawLog = "\u{1B}[32mVITE v5.0\u{1B}[0m ready in \u{1B}[1m120ms\u{1B}[0m"
    #expect(LocalServiceProcessTree.stripANSI(rawLog) == "VITE v5.0 ready in 120ms")

    // 4. LocalServiceDetector 自动识别 package.json + pnpm-lock.yaml 与端口推导
    let tmpDir = FileManager.default.temporaryDirectory.appending(path: "devtools-svc-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let pkgJSON = """
    {
      "name": "web-app",
      "scripts": {
        "dev": "vite --port 5178",
        "build": "vite build"
      }
    }
    """
    try pkgJSON.write(to: tmpDir.appending(path: "package.json"), atomically: true, encoding: .utf8)
    try "".write(to: tmpDir.appending(path: "pnpm-lock.yaml"), atomically: true, encoding: .utf8)

    let suggestions = LocalServiceDetector.detectSuggestions(in: tmpDir.path)
    #expect(suggestions.count == 1)
    #expect(suggestions[0].command == "pnpm dev")
    #expect(suggestions[0].expectedPort == 5178)
    #expect(suggestions[0].source == "package.json")
}

@Test func curlParserAndVariableSubstitutionHandleRealWorldCommands() throws {
    // 1. Chrome DevTools 多行续行 + $'...' + -H + --data-raw + -b + -k
    let chromeCurl = """
    curl 'https://api.example.com/v1/orders' \\
      -H 'Authorization: Bearer {{token}}' \\
      -H 'Content-Type: application/json' \\
      -b 'sid=xyz; theme=light' \\
      --data-raw $'{"note":"line1\\nline2","amount":99}' \\
      -k --compressed
    """
    let parsed = try CurlParser.parse(chromeCurl).get()
    #expect(parsed.method == .post)
    #expect(parsed.urlString == "https://api.example.com/v1/orders")
    #expect(parsed.allowInsecureTLS)
    #expect(parsed.body == "{\"note\":\"line1\nline2\",\"amount\":99}")
    #expect(parsed.headers.first { $0.name == "Authorization" }?.value == "Bearer {{token}}")
    #expect(parsed.headers.first { $0.name == "Cookie" }?.value == "sid=xyz; theme=light")

    // 2. -G 将 -d 拼接为 GET Query 参数
    let getCurl = #"curl -G "https://api.example.com/search" -d "q=iron" -d "page=2""#
    let getParsed = try CurlParser.parse(getCurl).get()
    #expect(getParsed.method == .get)
    #expect(getParsed.urlString == "https://api.example.com/search?q=iron&page=2")
    #expect(getParsed.body.isEmpty)

    // 3. --json 自动补充 Content-Type 与 Accept
    let jsonCurl = #"curl --json '{"ok":true}' https://api.example.com/ping"#
    let jsonParsed = try CurlParser.parse(jsonCurl).get()
    #expect(jsonParsed.method == .post)
    #expect(jsonParsed.headers.contains { $0.name == "Content-Type" && $0.value == "application/json" })
    #expect(jsonParsed.headers.contains { $0.name == "Accept" && $0.value == "application/json" })

    // 4. 格式化导出与往返解析一致
    let formatted = CurlParser.format(parsed)
    let reparsed = try CurlParser.parse(formatted).get()
    #expect(reparsed.method == parsed.method)
    #expect(reparsed.urlString == parsed.urlString)
    #expect(reparsed.body == parsed.body)
    #expect(reparsed.allowInsecureTLS == parsed.allowInsecureTLS)

    // 5. 环境变量替换尊重开关且保留未定义变量
    let vars = [
        HTTPEnvVariable(key: "token", value: "secret-123", isEnabled: true),
        HTTPEnvVariable(key: "disabled", value: "nope", isEnabled: false),
    ]
    let resolved = HTTPReplayEngine.resolveVariables(in: "Bearer {{token}} / {{disabled}} / {{missing}}", variables: vars)
    #expect(resolved == "Bearer secret-123 / {{disabled}} / {{missing}}")
}

@Test func hostsProcessorValidatesDetectsConflictsAndMergesSafely() {
    // 1. IP 校验（IPv4、IPv6、带作用域 IPv6 与非法地址）
    #expect(HostsFileProcessor.isValidIPAddress("127.0.0.1"))
    #expect(HostsFileProcessor.isValidIPAddress("::1"))
    #expect(HostsFileProcessor.isValidIPAddress("fe80::1%lo0"))
    #expect(!HostsFileProcessor.isValidIPAddress("999.1.1.1"))
    #expect(!HostsFileProcessor.isValidIPAddress("not-an-ip"))

    // 2. 行解析与行号错误提示
    let sample = """
    # 注释行
    127.0.0.1 api.dev.local auth.dev.local # 行尾注释
    10.0.0.256 bad-ip.local
    127.0.0.1
    127.0.0.1 https://with-scheme.local
    """
    let parsed = HostsFileProcessor.parseEntries(from: sample, profileID: "p1", profileName: "联调")
    #expect(parsed.entries.count == 1)
    #expect(parsed.entries[0].ip == "127.0.0.1")
    #expect(parsed.entries[0].domains == ["api.dev.local", "auth.dev.local"])
    #expect(parsed.issues.map(\.lineNumber) == [3, 4, 5])

    // 3. 跨分组冲突检测（仅启用分组参与，同 IP 不报冲突）
    let p1 = HostsProfile(id: "1", name: "测试", content: "10.0.0.1 api.example.com\n10.0.0.2 same.example.com", isEnabled: true)
    let p2 = HostsProfile(id: "2", name: "预发", content: "10.0.0.9 api.example.com\n10.0.0.2 same.example.com", isEnabled: true)
    let p3 = HostsProfile(id: "3", name: "未启用", content: "10.0.0.88 api.example.com", isEnabled: false)
    let conflicts = HostsFileProcessor.detectConflicts(in: [p1, p2, p3])
    #expect(conflicts.count == 1)
    #expect(conflicts[0].domain == "api.example.com")
    #expect(conflicts[0].assignments.count == 2)

    // 4. 非破坏性合并：首次追加、重复合并幂等替换、全关闭后无损还原
    let systemHosts = """
    ##
    # Host Database
    ##
    127.0.0.1 localhost
    ::1 localhost
    """
    let mergedOnce = HostsFileProcessor.merge(systemContent: systemHosts, profiles: [p1])
    #expect(mergedOnce.contains("127.0.0.1 localhost"))
    #expect(mergedOnce.contains(HostsFileProcessor.startMarker))
    #expect(mergedOnce.contains("# [测试]\n10.0.0.1 api.example.com"))
    #expect(mergedOnce.contains(HostsFileProcessor.endMarker))

    // 重复合并替换为 p2，且不产生重复托管块
    let mergedTwice = HostsFileProcessor.merge(systemContent: mergedOnce, profiles: [p2])
    #expect(mergedTwice.components(separatedBy: HostsFileProcessor.startMarker).count == 2)
    #expect(mergedTwice.contains("10.0.0.9 api.example.com"))
    #expect(!mergedTwice.contains("10.0.0.1 api.example.com"))

    // 全部停用后干净移除托管块并保留原始系统条目
    let restored = HostsFileProcessor.merge(systemContent: mergedTwice, profiles: [])
    #expect(!restored.contains(HostsFileProcessor.startMarker))
    #expect(!restored.contains(HostsFileProcessor.endMarker))
    #expect(restored.contains("127.0.0.1 localhost"))
    #expect(restored.contains("::1 localhost"))
}
