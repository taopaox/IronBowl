import AppKit
import Foundation
import WebKit

/// 内嵌网页链接的外部浏览器跳转判定（用于支持 `⌘ + 鼠标左键` 在默认浏览器打开链接）。
public enum WebLinkNavigation {
    /// macOS WebKit 中鼠标左键对应的 `WKNavigationAction.buttonNumber`。
    public nonisolated static let leftMouseButtonNumber = 1

    /// 最近一次 `⌘ + 左键` 点击的有效窗口期（用于补齐 JS `window.open` 丢失修饰键的场景）。
    public nonisolated static let recentCommandClickWindow: TimeInterval = 1.0

    /// 仅按下 Command 键（允许同时带 Caps Lock / Shift，排除 Option / Control 组合）。
    public nonisolated static func isCommandLeftClickModifier(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .option, .control]) == [.command]
    }

    /// 判断 URL 是否允许交给系统默认浏览器打开（仅限未屏蔽的 `http` / `https`）。
    public nonisolated static func isExternalBrowserURL(
        _ url: URL,
        blockedSchemes: Set<String> = []
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !blockedSchemes.contains(scheme) else {
            return false
        }
        return scheme == "http" || scheme == "https"
    }

    /// 判断 `decidePolicyFor navigationAction` 是否应拦截并在默认浏览器打开。
    public nonisolated static func shouldOpenExternallyOnNavigation(
        url: URL,
        navigationType: WKNavigationType,
        modifierFlags: NSEvent.ModifierFlags,
        buttonNumber: Int,
        blockedSchemes: Set<String> = []
    ) -> Bool {
        guard isExternalBrowserURL(url, blockedSchemes: blockedSchemes) else { return false }
        guard navigationType == .linkActivated else { return false }
        guard buttonNumber == leftMouseButtonNumber else { return false }
        return isCommandLeftClickModifier(modifierFlags)
    }

    /// 判断 `createWebViewWith`（如 `target="_blank"` 或 JS `window.open`）是否应改为在默认浏览器打开。
    public nonisolated static func shouldOpenExternallyOnCreateWebView(
        url: URL,
        navigationType: WKNavigationType,
        modifierFlags: NSEvent.ModifierFlags,
        buttonNumber: Int,
        hasRecentCommandLeftClick: Bool,
        blockedSchemes: Set<String> = []
    ) -> Bool {
        guard isExternalBrowserURL(url, blockedSchemes: blockedSchemes) else { return false }
        if isCommandLeftClickModifier(modifierFlags),
           buttonNumber == leftMouseButtonNumber || buttonNumber == 0 {
            return true
        }
        if buttonNumber == 0, navigationType == .other, hasRecentCommandLeftClick {
            return true
        }
        return false
    }

    /// 针对 `decidePolicyFor navigationAction` 的便捷封装。
    public static func externalURLForNavigation(
        action: WKNavigationAction,
        webView: WKWebView? = nil,
        blockedSchemes: Set<String> = []
    ) -> URL? {
        guard let url = action.request.url else { return nil }
        guard shouldOpenExternallyOnNavigation(
            url: url,
            navigationType: action.navigationType,
            modifierFlags: action.modifierFlags,
            buttonNumber: action.buttonNumber,
            blockedSchemes: blockedSchemes
        ) else {
            return nil
        }
        (webView as? IronBowlWebView)?.clearRecentCommandLeftClick()
        return url
    }

    /// 针对 `createWebViewWith` 的便捷封装；命中时同步消费最近一次 `⌘ + 左键` 状态。
    public static func externalURLForCreateWebView(
        action: WKNavigationAction,
        webView: WKWebView? = nil,
        blockedSchemes: Set<String> = []
    ) -> URL? {
        guard let url = action.request.url else { return nil }
        let trackedWebView = webView as? IronBowlWebView
        let hasRecentClick = trackedWebView?.hasRecentCommandLeftClick() ?? false
        guard shouldOpenExternallyOnCreateWebView(
            url: url,
            navigationType: action.navigationType,
            modifierFlags: action.modifierFlags,
            buttonNumber: action.buttonNumber,
            hasRecentCommandLeftClick: hasRecentClick,
            blockedSchemes: blockedSchemes
        ) else {
            return nil
        }
        trackedWebView?.clearRecentCommandLeftClick()
        return url
    }
}

/// 具备 `⌘ + 鼠标左键` 点击追踪能力的 `WKWebView` 子类，用于补齐 JS `window.open` 丢失修饰键的场景。
public final class IronBowlWebView: WKWebView {
    private var lastCommandLeftClickAt: Date?

    public override func mouseDown(with event: NSEvent) {
        if WebLinkNavigation.isCommandLeftClickModifier(event.modifierFlags) {
            lastCommandLeftClickAt = Date()
        } else {
            lastCommandLeftClickAt = nil
        }
        super.mouseDown(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        if WebLinkNavigation.isCommandLeftClickModifier(event.modifierFlags) {
            lastCommandLeftClickAt = Date()
        } else {
            lastCommandLeftClickAt = nil
        }
        super.mouseUp(with: event)
    }

    public override func rightMouseDown(with event: NSEvent) {
        lastCommandLeftClickAt = nil
        super.rightMouseDown(with: event)
    }

    public override func otherMouseDown(with event: NSEvent) {
        lastCommandLeftClickAt = nil
        super.otherMouseDown(with: event)
    }

    public func hasRecentCommandLeftClick(
        within interval: TimeInterval = WebLinkNavigation.recentCommandClickWindow,
        now: Date = Date()
    ) -> Bool {
        guard let timestamp = lastCommandLeftClickAt else { return false }
        let elapsed = now.timeIntervalSince(timestamp)
        return elapsed >= 0 && elapsed <= interval
    }

    public func clearRecentCommandLeftClick() {
        lastCommandLeftClickAt = nil
    }

    func recordCommandLeftClick(at date: Date = Date()) {
        lastCommandLeftClickAt = date
    }
}
