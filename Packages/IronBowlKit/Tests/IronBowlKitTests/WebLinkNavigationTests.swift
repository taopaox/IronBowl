import AppKit
import Foundation
import Testing
import WebKit
@testable import IronBowlKit

@Test func commandLeftClickNavigationPolicy() {
    let httpsURL = URL(string: "https://example.com/doc")!
    let httpURL = URL(string: "http://localhost:3000/page")!
    let feishuURL = URL(string: "feishu://open/doc")!
    let aboutURL = URL(string: "about:blank")!

    // ⌘ + 鼠标左键点击 http/https 链接应跳转默认浏览器
    #expect(WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: httpsURL,
        navigationType: .linkActivated,
        modifierFlags: [.command],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber
    ))
    #expect(WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: httpURL,
        navigationType: .linkActivated,
        modifierFlags: [.command, .capsLock],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber
    ))
    #expect(WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: httpsURL,
        navigationType: .linkActivated,
        modifierFlags: [.command, .shift],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber
    ))

    // 普通左键、额外组合键、非左键、非链接激活、非 http(s) 协议均不应触发外链跳转
    #expect(!WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: httpsURL,
        navigationType: .linkActivated,
        modifierFlags: [],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber
    ))
    #expect(!WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: httpsURL,
        navigationType: .linkActivated,
        modifierFlags: [.command, .option],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber
    ))
    #expect(!WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: httpsURL,
        navigationType: .linkActivated,
        modifierFlags: [.control],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber
    ))
    #expect(!WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: httpsURL,
        navigationType: .linkActivated,
        modifierFlags: [.command],
        buttonNumber: 0
    ))
    #expect(!WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: httpsURL,
        navigationType: .other,
        modifierFlags: [.command],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber
    ))
    #expect(!WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: feishuURL,
        navigationType: .linkActivated,
        modifierFlags: [.command],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber,
        blockedSchemes: ["feishu"]
    ))
    #expect(!WebLinkNavigation.shouldOpenExternallyOnNavigation(
        url: aboutURL,
        navigationType: .linkActivated,
        modifierFlags: [.command],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber
    ))
}

@Test func commandLeftClickCreateWebViewPolicy() {
    let httpsURL = URL(string: "https://example.com/popup")!
    let aboutURL = URL(string: "about:blank")!

    // 直接携带 Command 修饰键的弹出请求
    #expect(WebLinkNavigation.shouldOpenExternallyOnCreateWebView(
        url: httpsURL,
        navigationType: .linkActivated,
        modifierFlags: [.command],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber,
        hasRecentCommandLeftClick: false
    ))

    // JS window.open 丢失修饰键时，依赖最近一次 ⌘ + 左键 窗口期判定
    #expect(WebLinkNavigation.shouldOpenExternallyOnCreateWebView(
        url: httpsURL,
        navigationType: .other,
        modifierFlags: [],
        buttonNumber: 0,
        hasRecentCommandLeftClick: true
    ))

    // 普通点击触发 window.open 或 target="_blank" 时保持在内置网页打开
    #expect(!WebLinkNavigation.shouldOpenExternallyOnCreateWebView(
        url: httpsURL,
        navigationType: .other,
        modifierFlags: [],
        buttonNumber: 0,
        hasRecentCommandLeftClick: false
    ))
    #expect(!WebLinkNavigation.shouldOpenExternallyOnCreateWebView(
        url: httpsURL,
        navigationType: .linkActivated,
        modifierFlags: [],
        buttonNumber: WebLinkNavigation.leftMouseButtonNumber,
        hasRecentCommandLeftClick: true
    ))
    #expect(!WebLinkNavigation.shouldOpenExternallyOnCreateWebView(
        url: aboutURL,
        navigationType: .other,
        modifierFlags: [],
        buttonNumber: 0,
        hasRecentCommandLeftClick: true
    ))
}

@MainActor @Test func ironBowlWebViewTracksRecentCommandClick() {
    let webView = IronBowlWebView(frame: .zero, configuration: WKWebViewConfiguration())
    let t0 = Date()

    #expect(!webView.hasRecentCommandLeftClick(now: t0))

    webView.recordCommandLeftClick(at: t0)
    #expect(webView.hasRecentCommandLeftClick(within: 1.0, now: t0.addingTimeInterval(0.3)))
    #expect(!webView.hasRecentCommandLeftClick(within: 1.0, now: t0.addingTimeInterval(1.5)))

    webView.clearRecentCommandLeftClick()
    #expect(!webView.hasRecentCommandLeftClick(within: 1.0, now: t0.addingTimeInterval(0.1)))
}

@MainActor @Test func webSessionCommandLeftClickOpensExternalBrowser() async {
    _ = NSApplication.shared
    let session = WebSession(id: "cmd-click-test", initialURL: "about:blank", startActive: true)
    defer { session.teardown() }

    var openedURLs: [URL] = []
    session.openExternalURL = { url in
        openedURLs.append(url)
    }

    guard let webView = session.webView else {
        Issue.record("WebSession should create an IronBowlWebView when startActive is true")
        return
    }
    #expect(webView is IronBowlWebView)

    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    window.contentView = webView

    let html = """
    <html><body style="margin:0;padding:0">
    <a href="https://example.com/normal" style="display:block;width:240px;height:60px;">Normal</a>
    <a href="https://example.com/blank" target="_blank" style="display:block;width:240px;height:60px;">Blank</a>
    <div onclick="window.open('https://example.com/jsopen')" style="display:block;width:240px;height:60px;">JSOpen</div>
    </body></html>
    """
    webView.loadHTMLString(html, baseURL: URL(string: "https://local.test/"))
    try? await Task.sleep(for: .milliseconds(500))

    func click(yFromTop: CGFloat, command: Bool) async {
        let point = NSPoint(x: 50, y: 300 - yFromTop)
        let flags: NSEvent.ModifierFlags = command ? [.command] : []
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: point,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: point,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime + 0.02,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        )!
        webView.mouseDown(with: down)
        webView.mouseUp(with: up)
        try? await Task.sleep(for: .milliseconds(250))
    }

    await click(yFromTop: 30, command: true)
    await click(yFromTop: 90, command: true)
    await click(yFromTop: 150, command: true)

    #expect(openedURLs.map(\.absoluteString) == [
        "https://example.com/normal",
        "https://example.com/blank",
        "https://example.com/jsopen",
    ])
}
