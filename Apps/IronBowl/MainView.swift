import AIWebPlugin
import AppKit
import FeishuPlugin
import IronBowlKit
import Observation
import SwiftUI

/// 主窗口：左边浅灰侧栏，右边白色内容区（WorkBuddy 风格）。
struct MainView: View {
    static let sidebarAnimation: Animation = .spring(duration: 0.26, bounce: 0)

    @Bindable var app: AppModel
    @AppStorage("sidebarCollapsed") private var storedCollapsed = false
    @State private var collapsed = UserDefaults.standard.bool(forKey: "sidebarCollapsed")

    private func setSidebarCollapsed(_ next: Bool) {
        guard collapsed != next else { return }
        withAnimation(Self.sidebarAnimation) {
            collapsed = next
        }
        storedCollapsed = next
    }

    var body: some View {
        let sidebarWidth = DS.s(216)
        let totalSidebarWidth = sidebarWidth + 1

        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    Sidebar(app: app, isVisible: !collapsed && app.isMainWindowOpen)
                        .frame(width: sidebarWidth)
                    Rectangle().fill(DS.border).frame(width: 1)
                }
                .frame(width: totalSidebarWidth)
                .frame(width: collapsed ? 0 : totalSidebarWidth, alignment: .trailing)
                .clipped()
                .allowsHitTesting(!collapsed)
                .accessibilityHidden(collapsed)

                detail
                    .environment(\.sidebarCollapsed, collapsed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DS.canvas)
            }

            Button {
                setSidebarCollapsed(!collapsed)
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(.dsGhost)
            .help(collapsed ? "展开侧边栏" : "收起侧边栏")
            .padding(.leading, collapsed ? 82 : sidebarWidth - DS.s(32) - 10)
            .padding(.top, collapsed ? 10 : 6)
        }
        .animation(Self.sidebarAnimation, value: collapsed)
        .onChange(of: storedCollapsed) { _, newValue in
            guard collapsed != newValue else { return }
            withAnimation(Self.sidebarAnimation) {
                collapsed = newValue
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 860, minHeight: 600)
        .id(app.fontScale)
        .environment(\.locale, CN.locale)
        .sheet(isPresented: $app.showOvertimeEditorSheet) {
            DSOvertimeEditorView(workCalendar: app.workCalendar, date: Date()) {
                app.showOvertimeEditorSheet = false
            }
            .frame(width: DS.s(320))
        }
    }

    @ViewBuilder
    private var detail: some View {
        let enabledIDs = app.enabledIDs
        let selectedWebPlugin: IronBowlPlugin? = {
            guard let selection = app.selection,
                  selection == FeishuPlugin.pluginID || selection == AIWebPlugin.pluginID,
                  let plugin = app.plugin(selection),
                  enabledIDs.contains(plugin.id) else {
                return nil
            }
            return plugin
        }()

        let activeNativeID: String? = {
            guard selectedWebPlugin == nil else { return nil }
            if app.selection == AppModel.agentID {
                return AppModel.agentID
            }
            if app.selection == AppModel.remindersID {
                return AppModel.remindersID
            }
            if let plugin = app.plugin(app.selection), enabledIDs.contains(plugin.id) {
                return plugin.id
            }
            return AppModel.homeID
        }()

        let validNativeIDs: Set<String> = {
            var set: Set<String> = [AppModel.homeID, AppModel.agentID, AppModel.remindersID]
            for p in app.enabledPlugins where p.id != FeishuPlugin.pluginID && p.id != AIWebPlugin.pluginID {
                set.insert(p.id)
            }
            return set
        }()

        ZStack {
            NativePageDeck(
                app: app,
                activePageID: activeNativeID,
                validPageIDs: validNativeIDs,
                sidebarCollapsed: collapsed,
                trimToken: app.pageDeckTrimToken
            )
            .id(app.pageDeckResetToken)
            .allowsHitTesting(selectedWebPlugin == nil)
            .accessibilityHidden(selectedWebPlugin != nil)

            if app.isMainWindowOpen, let selectedWebPlugin {
                selectedWebPlugin.makeMainView()
                    .id(selectedWebPlugin.id)
            }
        }
    }
}

@Observable
private final class PageDeckEnvironment {
    var activePageID: String?
    var sidebarCollapsed = false
}

private struct PageDeckWrapperView: View {
    let pageID: String
    let deckEnv: PageDeckEnvironment
    let content: AnyView

    var body: some View {
        content
            .environment(\.sidebarCollapsed, deckEnv.sidebarCollapsed)
            .environment(\.isPageActive, deckEnv.activePageID == pageID)
            .environment(\.locale, CN.locale)
    }
}

/// 原生页面 AppKit 保活容器：按 pageID 缓存 NSHostingView（sizingOptions = []），切页仅切换 isHidden，兼顾瞬时切换与滚动/编辑器状态保留。
private struct NativePageDeck: NSViewRepresentable {
    let app: AppModel
    let activePageID: String?
    let validPageIDs: Set<String>
    let sidebarCollapsed: Bool
    let trimToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PageDeckContainerView {
        let view = PageDeckContainerView()
        updateView(view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: PageDeckContainerView, context: Context) {
        updateView(nsView, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ nsView: PageDeckContainerView, coordinator: Coordinator) {
        nsView.clearAll()
    }

    private func updateView(_ container: PageDeckContainerView, coordinator: Coordinator) {
        coordinator.environment.sidebarCollapsed = sidebarCollapsed
        coordinator.environment.activePageID = activePageID
        if coordinator.lastTrimToken != trimToken {
            coordinator.lastTrimToken = trimToken
            container.trimInactivePages(keepActiveID: activePageID)
        }
        container.syncPages(
            activePageID: activePageID,
            validPageIDs: validPageIDs,
            deckEnv: coordinator.environment
        ) { pageID in
            makePageContent(for: pageID)
        }
    }

    private func makePageContent(for pageID: String) -> AnyView {
        if pageID == AppModel.homeID {
            return AnyView(TodayView(app: app))
        }
        if pageID == AppModel.agentID {
            return AnyView(AgentChatView(app: app))
        }
        if pageID == AppModel.remindersID {
            return AnyView(RemindersView(app: app))
        }
        if let plugin = app.plugin(pageID) {
            return plugin.makeMainView()
        }
        return AnyView(TodayView(app: app))
    }

    final class Coordinator {
        let environment = PageDeckEnvironment()
        var lastTrimToken = 0
    }
}

private final class PageDeckContainerView: NSView {
    private static let maxCachedPages = 8

    private var cachedHostingViews: [String: NSHostingView<PageDeckWrapperView>] = [:]
    private var lruOrder: [String] = []
    private var currentActiveID: String?

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        for host in cachedHostingViews.values where !host.isHidden {
            if host.frame != bounds {
                host.frame = bounds
            }
        }
    }

    func syncPages(
        activePageID: String?,
        validPageIDs: Set<String>,
        deckEnv: PageDeckEnvironment,
        makeContent: (String) -> AnyView
    ) {
        // 移除已被停用或无效的插件页缓存
        let obsoleteIDs = cachedHostingViews.keys.filter { !validPageIDs.contains($0) }
        for id in obsoleteIDs {
            evictPage(id: id)
        }

        if let activePageID, cachedHostingViews[activePageID] == nil {
            let wrapper = PageDeckWrapperView(
                pageID: activePageID,
                deckEnv: deckEnv,
                content: makeContent(activePageID)
            )
            let host = NSHostingView(rootView: wrapper)
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            host.frame = bounds
            host.isHidden = true
            addSubview(host)
            cachedHostingViews[activePageID] = host
        }

        if let activePageID {
            lruOrder.removeAll { $0 == activePageID }
            lruOrder.append(activePageID)
        }

        // 先切换显隐再做淘汰，避免闪烁
        if currentActiveID != activePageID || activePageID == nil {
            for (id, host) in cachedHostingViews {
                let shouldShow = (id == activePageID)
                if shouldShow && host.frame != bounds {
                    host.frame = bounds
                }
                if host.isHidden == shouldShow {
                    host.isHidden = !shouldShow
                }
            }
            currentActiveID = activePageID
        } else if let activePageID, let activeHost = cachedHostingViews[activePageID], activeHost.frame != bounds {
            activeHost.frame = bounds
        }

        isHidden = (activePageID == nil)

        while cachedHostingViews.count > Self.maxCachedPages {
            guard let victim = lruOrder.first(where: { $0 != activePageID && $0 != AppModel.homeID })
                    ?? lruOrder.first(where: { $0 != activePageID }) else {
                break
            }
            evictPage(id: victim)
        }
    }

    func trimInactivePages(keepActiveID: String?) {
        let toRemove = cachedHostingViews.keys.filter { $0 != AppModel.homeID && $0 != keepActiveID }
        for id in toRemove {
            evictPage(id: id)
        }
    }

    func clearAll() {
        for host in cachedHostingViews.values {
            host.removeFromSuperview()
        }
        cachedHostingViews.removeAll()
        lruOrder.removeAll()
        currentActiveID = nil
    }

    private func evictPage(id: String) {
        if let host = cachedHostingViews.removeValue(forKey: id) {
            host.removeFromSuperview()
        }
        lruOrder.removeAll { $0 == id }
    }
}

struct Sidebar: View {
    let app: AppModel
    let isVisible: Bool
    @AppStorage("sidebarCollapsedDirs") private var collapsedDirsRaw = ""
    @State private var renamingItem: SidebarPinnedItem?
    @State private var renameText = ""
    @State private var editingProfile = false
    @State private var hoveringProfile = false

    private var collapsedDirs: Set<String> {
        Set(collapsedDirsRaw.split(separator: ",").map(String.init))
    }

    private func isDirCollapsed(_ id: String) -> Bool {
        collapsedDirs.contains(id)
    }

    private func toggleDir(_ id: String) {
        var set = collapsedDirs
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        collapsedDirsRaw = set.sorted().joined(separator: ",")
    }

    private func expandDir(_ id: String) {
        var set = collapsedDirs
        guard set.remove(id) != nil else { return }
        collapsedDirsRaw = set.sorted().joined(separator: ",")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部：与红绿灯、展开/收起按钮同一行展示品牌名与版本号
            HStack(spacing: 5) {
                Text(AppBrand.name)
                    .font(DS.font(14.5, .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text(Bundle.main.displayVersion)
                    .font(DS.font(10, .medium))
                    .monospacedDigit()
                    .foregroundStyle(DS.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(DS.well, in: .capsule)
            }
            .padding(.leading, 78)
            .padding(.trailing, DS.s(32) + 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: DS.s(28) + 12)
            .windowTitleBar()
            .help("\(AppBrand.name) \(Bundle.main.fullVersion)\n\(AppBrand.slogan)")

            DSSloganView(style: .compact)
                .padding(.horizontal, 12)
                .padding(.bottom, 7)
                .help(AppBrand.slogan)

            Button {
                app.commandPalette.show()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(DS.font(12))
                        .foregroundStyle(DS.textTertiary)
                    Text("搜索或命令…")
                        .font(DS.font(12.5))
                        .foregroundStyle(DS.textSecondary)
                    Spacer(minLength: 0)
                    Text("⌘K")
                        .font(DS.font(10.5, .medium))
                        .foregroundStyle(DS.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(DS.card, in: .rect(cornerRadius: 4))
                }
                .padding(.horizontal, 9)
                .frame(height: DS.s(28))
                .background(DS.selected, in: .rect(cornerRadius: DS.controlRadius))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("打开全局命令面板与全文搜索 (⌘K / ⌃⌥⌘K)")
            .padding(.horizontal, 10)
            .padding(.bottom, 6)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    let partitioned = SidebarPluginGrouping.partition(app.enabledPlugins)
                    let unreadCount = app.reminders.unreadCount
                    let runningAgentCount = app.chat.runningThreadIDs.count

                    DSSidebarItem("今天", systemImage: "house", selected: app.selection == AppModel.homeID) {
                        app.select(AppModel.homeID)
                    }
                    DSSidebarItem(
                        "Agent",
                        systemImage: "bubble.left.and.bubble.right",
                        selected: app.selection == AppModel.agentID,
                        badge: runningAgentCount > 0 ? (runningAgentCount == 1 ? "运行中" : "\(runningAgentCount) 运行中") : nil,
                        badgeColor: runningAgentCount > 0 ? DS.toggle : nil
                    ) {
                        app.select(AppModel.agentID)
                    }
                    DSSidebarItem(
                        "消息提醒",
                        systemImage: unreadCount > 0 ? "bell.badge" : "bell",
                        selected: app.selection == AppModel.remindersID,
                        badge: unreadCount > 0 ? (unreadCount > 99 ? "99+" : "\(unreadCount)") : nil,
                        badgeColor: unreadCount > 0 ? DS.danger : nil
                    ) {
                        app.select(AppModel.remindersID)
                    }
                    ForEach(partitioned.ungrouped, id: \.id) { plugin in
                        pluginRow(plugin)
                    }

                    ForEach(partitioned.sections) { section in
                        DSSidebarSection(section.title)
                        ForEach(section.plugins, id: \.id) { plugin in
                            pluginRow(plugin)
                        }
                    }

                    let pinned = app.enabledPlugins.flatMap(\.sidebarPinnedItems)
                    if !pinned.isEmpty {
                        DSSidebarSection("固定网页")
                        ForEach(pinned) { item in
                            PinnedSidebarRow(
                                item: item,
                                selected: app.selection == item.pluginID && item.isSelected,
                                onStartRename: {
                                    renameText = item.title
                                    renamingItem = item
                                }
                            )
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.never)

            Spacer(minLength: 0)
            SidebarStatusDock(app: app, isVisible: isVisible)

            let slogan = app.userProfile.effectiveSlogan
            let hasSlogan = slogan != nil
            HStack(spacing: 4) {
                Button {
                    editingProfile = true
                } label: {
                    HStack(spacing: 8) {
                        UserProfileAvatarView(
                            image: app.userProfile.avatarImage,
                            size: hasSlogan ? DS.s(28) : DS.s(22)
                        )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.userProfile.effectiveDisplayName)
                                .font(DS.font(13.5, .medium))
                                .foregroundStyle(DS.text)
                                .lineLimit(1)
                            if let slogan {
                                Text(slogan)
                                    .font(DS.font(11))
                                    .foregroundStyle(DS.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .background(hoveringProfile ? DS.hover : .clear, in: .rect(cornerRadius: DS.controlRadius))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hoveringProfile = $0 }
                .help(profileHelpText(name: app.userProfile.effectiveDisplayName, slogan: slogan))

                Button { app.openSettings() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.dsGhost)
                    .help("设置")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, hasSlogan ? 6 : 4)
            .frame(minHeight: hasSlogan ? DS.s(52) : DS.s(44))
            .overlay(alignment: .top) { Rectangle().fill(DS.border).frame(height: 1) }
        }
        .background(DS.sidebar)
        .sheet(isPresented: $editingProfile) {
            UserProfileEditorSheet(profile: app.userProfile) {
                editingProfile = false
            }
        }
        .sheet(item: $renamingItem) { item in
            VStack(alignment: .leading, spacing: 14) {
                Text("重命名固定网页").font(DS.sectionTitle)
                TextField("名称", text: $renameText)
                    .textFieldStyle(.ds)
                    .onSubmit {
                        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { item.onRename?(trimmed) }
                        renamingItem = nil
                    }
                HStack {
                    Spacer()
                    Button("取消") { renamingItem = nil }.buttonStyle(.dsSecondary)
                    Button("保存") {
                        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { item.onRename?(trimmed) }
                        renamingItem = nil
                    }
                    .buttonStyle(.dsPrimary)
                    .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: DS.s(320))
            .background(DS.card)
        }
    }

    private func profileHelpText(name: String, slogan: String?) -> String {
        if let slogan {
            return "\(name)\n\(slogan)\n点击编辑个人资料"
        }
        return "\(name)\n点击编辑个人资料"
    }

    @ViewBuilder
    private func pluginRow(_ plugin: IronBowlPlugin) -> some View {
        let children = plugin.sidebarChildren
        let hasSelectedChild = app.selection == plugin.id && (
            plugin.sidebarPinnedItems.contains(where: \.isSelected) ||
            children.contains(where: \.isSelected)
        )
        if plugin.isSidebarDirectory {
            SidebarDirectoryHeader(
                plugin: plugin,
                selected: app.selection == plugin.id && !hasSelectedChild,
                isCollapsed: isDirCollapsed(plugin.id),
                hasChildren: !children.isEmpty,
                onSelect: {
                    plugin.onSidebarSelect()
                    app.select(plugin.id)
                },
                onToggleCollapse: {
                    withAnimation(.snappy(duration: 0.18)) {
                        toggleDir(plugin.id)
                    }
                }
            )
            .onChange(of: children.count) { oldCount, newCount in
                if newCount > oldCount, isDirCollapsed(plugin.id) {
                    withAnimation(.snappy(duration: 0.18)) {
                        expandDir(plugin.id)
                    }
                }
            }
            if !isDirCollapsed(plugin.id), !children.isEmpty {
                ForEach(children) { item in
                    PinnedSidebarRow(
                        item: item,
                        selected: app.selection == item.pluginID && item.isSelected,
                        indent: 14,
                        onStartRename: {
                            renameText = item.title
                            renamingItem = item
                        }
                    )
                }
            }
        } else if plugin.isSidebarWebOpen {
            SidebarWebPluginRow(
                plugin: plugin,
                selected: app.selection == plugin.id && !hasSelectedChild,
                onSelect: {
                    plugin.onSidebarSelect()
                    app.select(plugin.id)
                }
            )
        } else {
            let badge = plugin.sidebarBadge
            DSSidebarItem(
                plugin.sidebarTitle,
                systemImage: plugin.systemImage,
                selected: app.selection == plugin.id && !hasSelectedChild,
                badge: plugin.isComingSoon ? "即将推出" : badge?.text,
                badgeColor: plugin.isComingSoon ? nil : badge?.color
            ) {
                plugin.onSidebarSelect()
                app.select(plugin.id)
            }
        }
    }
}

private struct SidebarWebPluginRow: View {
    let plugin: IronBowlPlugin
    let selected: Bool
    let onSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        let badge = plugin.sidebarBadge
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 9) {
                    Image(systemName: plugin.systemImage)
                        .font(DS.font(15))
                        .frame(width: DS.s(18))
                    Text(plugin.sidebarTitle)
                        .font(DS.font(14.5))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let badge {
                        Text(badge.text)
                            .font(DS.font(10.5, .semibold))
                            .foregroundStyle(badge.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badge.color.opacity(0.14), in: .capsule)
                            .overlay { Capsule().strokeBorder(badge.color.opacity(0.32)) }
                    }
                }
                .foregroundStyle(DS.text)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if hovering {
                HStack(spacing: 2) {
                    Menu {
                        menuContent()
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(DS.font(12))
                            .foregroundStyle(DS.textSecondary)
                            .frame(width: DS.s(22), height: DS.s(22))
                            .contentShape(.rect)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()

                    Button {
                        plugin.onSidebarCloseWeb()
                    } label: {
                        Image(systemName: "xmark")
                            .font(DS.font(11, .medium))
                            .foregroundStyle(DS.textSecondary)
                            .frame(width: DS.s(20), height: DS.s(20))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("关闭网页")
                }
            } else if badge == nil {
                if plugin.isSidebarWebSuspended {
                    Image(systemName: "moon.zzz")
                        .font(DS.font(11))
                        .foregroundStyle(DS.textTertiary)
                        .padding(.trailing, 3)
                } else {
                    Circle()
                        .fill(DS.success)
                        .frame(width: 6, height: 6)
                        .padding(.trailing, 5)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: DS.s(30))
        .background(selected ? DS.selected : hovering ? DS.hover : .clear, in: .rect(cornerRadius: DS.controlRadius))
        .contentShape(.rect)
        .help(plugin.isSidebarWebSuspended ? "\(plugin.sidebarTitle)（已休眠省内存，点击唤醒）" : plugin.sidebarTitle)
        .onHover { hovering = $0 }
        .contextMenu { menuContent() }
    }

    @ViewBuilder
    private func menuContent() -> some View {
        Button("打开\(plugin.sidebarTitle)", action: onSelect)
        Divider()
        Button("立即休眠") {
            plugin.onSidebarSuspendWeb()
        }
        .disabled(plugin.isSidebarWebSuspended || !plugin.isSidebarWebOpen)
        Button(plugin.isSidebarWebNeverSuspend ? "取消免休眠" : "设为免休眠") {
            plugin.onSidebarToggleNeverSuspend()
        }
        Button("关闭网页") {
            plugin.onSidebarCloseWeb()
        }
    }
}

private struct SidebarDirectoryHeader: View {
    let plugin: IronBowlPlugin
    let selected: Bool
    let isCollapsed: Bool
    let hasChildren: Bool
    let onSelect: () -> Void
    let onToggleCollapse: () -> Void
    @State private var hovering = false

    var body: some View {
        let badge = plugin.sidebarBadge
        let webOpen = plugin.isSidebarWebOpen
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 9) {
                    Image(systemName: plugin.systemImage)
                        .font(DS.font(15))
                        .frame(width: DS.s(18))
                    Text(plugin.sidebarTitle)
                        .font(DS.font(14.5))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let badge {
                        Text(badge.text)
                            .font(DS.font(10.5, .semibold))
                            .foregroundStyle(badge.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badge.color.opacity(0.14), in: .capsule)
                            .overlay { Capsule().strokeBorder(badge.color.opacity(0.32)) }
                    }
                }
                .foregroundStyle(DS.text)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if webOpen {
                if hovering {
                    HStack(spacing: 2) {
                        Menu {
                            webMenuContent()
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(DS.font(12))
                                .foregroundStyle(DS.textSecondary)
                                .frame(width: DS.s(22), height: DS.s(22))
                                .contentShape(.rect)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()

                        Button {
                            plugin.onSidebarCloseWeb()
                        } label: {
                            Image(systemName: "xmark")
                                .font(DS.font(11, .medium))
                                .foregroundStyle(DS.textSecondary)
                                .frame(width: DS.s(20), height: DS.s(20))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("关闭网页")
                    }
                } else if badge == nil {
                    if plugin.isSidebarWebSuspended {
                        Image(systemName: "moon.zzz")
                            .font(DS.font(11))
                            .foregroundStyle(DS.textTertiary)
                            .padding(.trailing, hasChildren ? 1 : 3)
                    } else {
                        Circle()
                            .fill(DS.success)
                            .frame(width: 6, height: 6)
                            .padding(.trailing, hasChildren ? 2 : 5)
                    }
                }
            }

            if hasChildren {
                Button(action: onToggleCollapse) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(DS.font(11, .semibold))
                        .foregroundStyle(DS.textTertiary)
                        .frame(width: DS.s(20), height: DS.s(20))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(isCollapsed ? "展开 \(plugin.sidebarTitle) 目录" : "收起 \(plugin.sidebarTitle) 目录")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: DS.s(30))
        .background(selected ? DS.selected : hovering ? DS.hover : .clear, in: .rect(cornerRadius: DS.controlRadius))
        .contentShape(.rect)
        .help(webOpen && plugin.isSidebarWebSuspended ? "\(plugin.sidebarTitle)（已休眠省内存，点击唤醒）" : plugin.sidebarTitle)
        .onHover { hovering = $0 }
        .contextMenu {
            if webOpen {
                webMenuContent()
            }
        }
    }

    @ViewBuilder
    private func webMenuContent() -> some View {
        Button("打开\(plugin.sidebarTitle)", action: onSelect)
        Divider()
        Button("立即休眠") {
            plugin.onSidebarSuspendWeb()
        }
        .disabled(plugin.isSidebarWebSuspended || !plugin.isSidebarWebOpen)
        Button(plugin.isSidebarWebNeverSuspend ? "取消免休眠" : "设为免休眠") {
            plugin.onSidebarToggleNeverSuspend()
        }
        Button("关闭网页") {
            plugin.onSidebarCloseWeb()
        }
    }
}

private struct PinnedSidebarRow: View {
    let item: SidebarPinnedItem
    let selected: Bool
    var indent: CGFloat = 0
    let onStartRename: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: item.action) {
                HStack(spacing: 9) {
                    if let iconImage = item.iconImage {
                        Group {
                            if item.iconIsTemplate {
                                Image(nsImage: iconImage)
                                    .resizable()
                                    .renderingMode(.template)
                                    .scaledToFit()
                                    .foregroundStyle(item.isSuspended ? DS.textSecondary : DS.text)
                            } else {
                                Image(nsImage: iconImage)
                                    .resizable()
                                    .scaledToFit()
                                    .opacity(item.isSuspended ? 0.7 : 1)
                            }
                        }
                        .frame(width: DS.s(16), height: DS.s(16))
                        .clipShape(.rect(cornerRadius: 4))
                        .frame(width: DS.s(18))
                    } else {
                        Image(systemName: item.systemImage)
                            .font(DS.font(14))
                            .frame(width: DS.s(18))
                    }
                    Text(item.title)
                        .font(DS.font(14))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(item.isSuspended ? DS.textSecondary : DS.text)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if hovering {
                HStack(spacing: 2) {
                    Menu {
                        menuContent()
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(DS.font(12))
                            .foregroundStyle(DS.textSecondary)
                            .frame(width: DS.s(22), height: DS.s(22))
                            .contentShape(.rect)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()

                    if item.isOpen, let onClose = item.onClose {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(DS.font(11, .medium))
                                .foregroundStyle(DS.textSecondary)
                                .frame(width: DS.s(20), height: DS.s(20))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("关闭网页")
                    }
                }
            } else if item.isSuspended {
                Image(systemName: "moon.zzz")
                    .font(DS.font(11))
                    .foregroundStyle(DS.textTertiary)
                    .padding(.trailing, 3)
            } else if item.isOpen {
                Circle()
                    .fill(DS.success)
                    .frame(width: 6, height: 6)
                    .padding(.trailing, 5)
            }
        }
        .padding(.leading, 10 + indent)
        .padding(.trailing, 10)
        .frame(height: DS.s(28))
        .background(selected ? DS.selected : hovering ? DS.hover : .clear, in: .rect(cornerRadius: DS.controlRadius))
        .contentShape(.rect)
        .help(item.isSuspended ? "\(item.subtitle ?? item.title)（已休眠省内存，点击唤醒）" : (item.subtitle ?? item.title))
        .onHover { hovering = $0 }
        .contextMenu { menuContent() }
    }

    @ViewBuilder
    private func menuContent() -> some View {
        if let onEdit = item.onEdit {
            Button("编辑…") { onEdit() }
        }
        if item.onRename != nil {
            Button("重命名…") { onStartRename() }
        }
        if let onMoveUp = item.onMoveUp {
            Button("上移") { onMoveUp() }.disabled(!item.canMoveUp)
        }
        if let onMoveDown = item.onMoveDown {
            Button("下移") { onMoveDown() }.disabled(!item.canMoveDown)
        }
        if item.onSuspendNow != nil || item.onToggleNeverSuspend != nil || (item.isOpen && item.onClose != nil) {
            Divider()
        }
        if let onSuspendNow = item.onSuspendNow {
            Button("立即休眠") { onSuspendNow() }.disabled(item.isSuspended || !item.isOpen)
        }
        if let onToggleNeverSuspend = item.onToggleNeverSuspend {
            Button(item.isNeverSuspend ? "取消免休眠" : "设为免休眠") { onToggleNeverSuspend() }
        }
        if item.isOpen, let onClose = item.onClose {
            Button("关闭网页") { onClose() }
        }
        if let onOpenInBrowser = item.onOpenInBrowser {
            Divider()
            Button("在浏览器中打开") { onOpenInBrowser() }
        }
        if item.onUnpin != nil || item.onDelete != nil {
            Divider()
        }
        if let onUnpin = item.onUnpin {
            Button("取消固定", role: .destructive) { onUnpin() }
        }
        if let onDelete = item.onDelete {
            Button("删除", role: .destructive) { onDelete() }
        }
    }
}

/// 侧栏左下角紧凑状态条：集成下班时间与性能监控（支持独立显隐及点击弹出详情）。
private struct SidebarStatusDock: View {
    let app: AppModel
    let isVisible: Bool

    var body: some View {
        let showOffWork = app.settings[AppKeys.sidebarShowOffWork]
        let showResource = app.settings[AppKeys.sidebarShowResourceMonitor]

        if showOffWork || showResource {
            VStack(spacing: 0) {
                if showOffWork {
                    TodayStatusRow(app: app, isVisible: isVisible)
                }
                if showOffWork && showResource {
                    Rectangle()
                        .fill(DS.border)
                        .frame(height: 1)
                        .padding(.horizontal, 8)
                }
                if showResource {
                    ResourceStatusRow(app: app, isVisible: isVisible)
                }
            }
            .background(DS.card, in: .rect(cornerRadius: 8))
            .clipShape(.rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(DS.border) }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
    }
}

private func resourceMeterColor(for ratio: Double) -> Color {
    if ratio >= 0.85 { return DS.danger }
    if ratio >= 0.70 { return DS.warning }
    return DS.toggle
}

/// 侧栏左下角紧凑行：实时 CPU 与内存占用（支持系统 / 饭碗切换、详情弹窗与右键隐藏）。
private struct ResourceStatusRow: View {
    let app: AppModel
    let isVisible: Bool
    @AppStorage("sidebarResourceScope") private var scopeRaw = ResourceScope.system.rawValue
    @State private var showDetail = false
    @State private var hovering = false

    private var scope: ResourceScope {
        ResourceScope(rawValue: scopeRaw) ?? .system
    }

    var body: some View {
        let snap = app.systemMonitor.snapshot
        let cpuRatio = scope == .system ? snap.systemCPUUsage : snap.appCPUUsage
        let memoryRatio = scope == .system ? snap.systemMemoryUsage : snap.appMemoryUsage
        let memoryText: String = {
            guard snap.systemMemoryTotalBytes > 0 else { return "—" }
            let bytes = scope == .system ? snap.systemMemoryUsedBytes : snap.appMemoryBytes
            return SystemResourceFormat.memoryCompact(bytes)
        }()

        HStack(spacing: 4) {
            Button {
                showDetail = true
            } label: {
                HStack(spacing: 6) {
                    metricItem(
                        label: "CPU",
                        value: SystemResourceFormat.cpu(cpuRatio),
                        tint: resourceMeterColor(for: cpuRatio ?? 0)
                    )
                    metricItem(
                        label: "内存",
                        value: memoryText,
                        tint: resourceMeterColor(for: memoryRatio)
                    )
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(tooltipText(for: snap))

            Button {
                scopeRaw = (scope == .system ? ResourceScope.app : ResourceScope.system).rawValue
            } label: {
                Text(scope.title)
                    .font(DS.font(10, .medium))
                    .foregroundStyle(DS.textSecondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(DS.well, in: .capsule)
            }
            .buttonStyle(.plain)
            .help("点击切换系统 / 饭碗视角")
        }
        .padding(.horizontal, 8)
        .frame(height: DS.s(26))
        .background(hovering ? DS.hover : .clear)
        .onHover { hovering = $0 }
        .onChange(of: isVisible) { _, visible in
            if !visible {
                showDetail = false
            }
        }
        .popover(isPresented: $showDetail, arrowEdge: .trailing) {
            ResourceDetailPopover(app: app, scopeRaw: $scopeRaw, isPresented: $showDetail)
        }
        .contextMenu {
            Button("查看性能明细") {
                showDetail = true
            }
            Button(scope == .system ? "切换为饭碗占用" : "切换为系统资源") {
                scopeRaw = (scope == .system ? ResourceScope.app : ResourceScope.system).rawValue
            }
            if app.webSessions.liveCount > 0 {
                Button("休眠后台网页") {
                    Task {
                        _ = await app.webSessions.suspendAllInactive()
                        try? await Task.sleep(for: .milliseconds(300))
                        app.systemMonitor.sampleNow()
                    }
                }
            }
            Divider()
            Button("隐藏性能监控") {
                app.settings[AppKeys.sidebarShowResourceMonitor] = false
            }
        }
        .task(id: isVisible) {
            guard isVisible else { return }
            await app.systemMonitor.run()
        }
    }

    private func metricItem(label: String, value: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)
            Text(label)
                .font(DS.font(10.5))
                .foregroundStyle(DS.textTertiary)
                .lineLimit(1)
            Text(value)
                .font(DS.font(11, .medium))
                .monospacedDigit()
                .foregroundStyle(DS.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private func tooltipText(for snap: SystemResourceSnapshot) -> String {
        if scope == .system {
            let memPct = SystemResourceFormat.percent(snap.systemMemoryUsage)
            return "整机 \(snap.cpuCoreCount) 核 · CPU \(SystemResourceFormat.cpu(snap.systemCPUUsage)) · 内存已用 \(SystemResourceFormat.memory(snap.systemMemoryUsedBytes)) / \(SystemResourceFormat.memory(snap.systemMemoryTotalBytes))（\(memPct)）\n点击查看明细"
        } else {
            let memPct = SystemResourceFormat.percent(snap.appMemoryUsage)
            return "饭碗共 \(snap.appProcessCount) 个进程（含活跃网页）· CPU \(SystemResourceFormat.cpu(snap.appCPUUsage)) · 物理内存 \(SystemResourceFormat.memory(snap.appMemoryBytes))（占整机 \(memPct)）\n点击查看并管理进程"
        }
    }
}

private struct ResourceDetailPopover: View {
    let app: AppModel
    @Binding var scopeRaw: String
    @Binding var isPresented: Bool

    enum SortMode: String, CaseIterable {
        case memory
        case cpu

        var title: String {
            switch self {
            case .memory: "按内存"
            case .cpu: "按 CPU"
            }
        }
    }

    @State private var sortMode: SortMode = .memory

    private var scope: ResourceScope {
        ResourceScope(rawValue: scopeRaw) ?? .system
    }

    var body: some View {
        let snap = app.systemMonitor.snapshot
        let items = sortedItems(snap.appItems)
        let hasSuspendable = items.contains(where: \.canSuspend)

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text("性能监控")
                        .font(DS.font(14, .semibold))
                        .foregroundStyle(DS.text)
                    Spacer(minLength: 8)
                    Text("侧栏显示")
                        .font(DS.font(11))
                        .foregroundStyle(DS.textTertiary)
                    HStack(spacing: 1) {
                        ForEach(ResourceScope.allCases, id: \.self) { option in
                            let selected = scope == option
                            Button {
                                scopeRaw = option.rawValue
                            } label: {
                                Text(option.title)
                                    .font(DS.font(11, selected ? .medium : .regular))
                                    .foregroundStyle(selected ? DS.text : DS.textTertiary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(selected ? DS.selected : .clear, in: .rect(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(DS.border) }
                }

                HStack(spacing: 8) {
                    overviewCard(
                        title: "系统",
                        subtitle: "\(snap.cpuCoreCount) 核",
                        cpuRatio: snap.systemCPUUsage,
                        memoryText: snap.systemMemoryTotalBytes > 0
                            ? SystemResourceFormat.memoryPair(used: snap.systemMemoryUsedBytes, total: snap.systemMemoryTotalBytes)
                            : "—",
                        memoryRatio: snap.systemMemoryUsage,
                        selected: scope == .system
                    ) {
                        scopeRaw = ResourceScope.system.rawValue
                    }

                    overviewCard(
                        title: "饭碗",
                        subtitle: "\(snap.appProcessCount) 进程",
                        cpuRatio: snap.appCPUUsage,
                        memoryText: SystemResourceFormat.memory(snap.appMemoryBytes),
                        memoryRatio: snap.appMemoryUsage,
                        selected: scope == .app
                    ) {
                        scopeRaw = ResourceScope.app.rawValue
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider().overlay(DS.border)

            HStack(alignment: .center, spacing: 8) {
                Text("饭碗进程明细（\(items.count)）")
                    .font(DS.font(12, .semibold))
                    .foregroundStyle(DS.text)
                Text("占整机 \(SystemResourceFormat.percent(snap.appMemoryUsage))")
                    .font(DS.font(11))
                    .foregroundStyle(DS.textTertiary)
                Spacer(minLength: 8)
                HStack(spacing: 1) {
                    ForEach(SortMode.allCases, id: \.self) { mode in
                        let selected = sortMode == mode
                        Button {
                            sortMode = mode
                        } label: {
                            Text(mode.title)
                                .font(DS.font(11, selected ? .medium : .regular))
                                .foregroundStyle(selected ? DS.text : DS.textTertiary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(selected ? DS.selected : .clear, in: .rect(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(DS.border) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider().overlay(DS.border)

            if items.isEmpty {
                Text("暂无进程占用数据")
                    .font(DS.body)
                    .foregroundStyle(DS.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: DS.s(120))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            ResourceDetailRow(
                                item: item,
                                totalAppMemory: snap.appMemoryBytes,
                                sortMode: sortMode,
                                onSuspend: {
                                    Task {
                                        for sid in item.sessionIDs {
                                            await app.webSessions.suspend(id: sid, force: true)
                                        }
                                        try? await Task.sleep(for: .milliseconds(300))
                                        app.systemMonitor.sampleNow()
                                    }
                                },
                                onClose: item.kind == .webPage && !item.sessionIDs.isEmpty ? {
                                    for sid in item.sessionIDs {
                                        app.closeWebSession(id: sid)
                                    }
                                    Task {
                                        try? await Task.sleep(for: .milliseconds(300))
                                        app.systemMonitor.sampleNow()
                                    }
                                } : nil
                            )
                            if index < items.count - 1 {
                                Divider().overlay(DS.border).padding(.horizontal, 14)
                            }
                        }
                    }
                }
                .frame(maxHeight: DS.s(280))
            }

            Divider().overlay(DS.border)

            HStack(spacing: 8) {
                Text("活跃网页 \(app.webSessions.liveCount) · 已休眠 \(app.webSessions.tombstonedCount)")
                    .font(DS.font(11.5))
                    .foregroundStyle(DS.textTertiary)
                Spacer(minLength: 4)
                if hasSuspendable {
                    Button("休眠后台网页") {
                        Task {
                            _ = await app.webSessions.suspendAllInactive()
                            try? await Task.sleep(for: .milliseconds(300))
                            app.systemMonitor.sampleNow()
                        }
                    }
                    .buttonStyle(.dsSecondary)
                }
                Button("设置") {
                    isPresented = false
                    app.openSettings(page: "web")
                }
                .buttonStyle(.dsGhost)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: DS.s(396))
        .background(DS.canvas)
        .id(app.fontScale)
        .environment(\.locale, CN.locale)
    }

    private func overviewCard(
        title: String,
        subtitle: String,
        cpuRatio: Double?,
        memoryText: String,
        memoryRatio: Double,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(DS.font(12, .semibold))
                        .foregroundStyle(DS.text)
                    Spacer(minLength: 4)
                    Text(subtitle)
                        .font(DS.font(10.5))
                        .foregroundStyle(DS.textTertiary)
                }

                ResourceMeterRow(
                    label: "CPU",
                    valueText: SystemResourceFormat.cpu(cpuRatio),
                    ratio: cpuRatio ?? 0,
                    tint: resourceMeterColor(for: cpuRatio ?? 0)
                )
                ResourceMeterRow(
                    label: "内存",
                    valueText: memoryText,
                    ratio: memoryRatio,
                    tint: resourceMeterColor(for: memoryRatio)
                )
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.card, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? DS.borderStrong : DS.border, lineWidth: selected ? 1.25 : 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func sortedItems(_ items: [AppResourceItem]) -> [AppResourceItem] {
        items.sorted { lhs, rhs in
            switch sortMode {
            case .memory:
                if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
                let lCPU = lhs.cpuUsage ?? -1
                let rCPU = rhs.cpuUsage ?? -1
                if lCPU != rCPU { return lCPU > rCPU }
                return lhs.pid < rhs.pid
            case .cpu:
                let lCPU = lhs.cpuUsage ?? -1
                let rCPU = rhs.cpuUsage ?? -1
                if lCPU != rCPU { return lCPU > rCPU }
                if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
                return lhs.pid < rhs.pid
            }
        }
    }
}

private struct ResourceDetailRow: View {
    let item: AppResourceItem
    let totalAppMemory: UInt64
    let sortMode: ResourceDetailPopover.SortMode
    let onSuspend: () -> Void
    let onClose: (() -> Void)?

    var body: some View {
        let memoryShare = totalAppMemory > 0 ? min(1, max(0, Double(item.memoryBytes) / Double(totalAppMemory))) : 0
        let barRatio = sortMode == .memory ? memoryShare : min(1, max(0, item.cpuUsage ?? 0))
        let detailPart = item.detail.map { " · \($0)" } ?? ""

        HStack(alignment: .center, spacing: 10) {
            Image(systemName: iconName)
                .font(DS.font(12))
                .foregroundStyle(iconColor)
                .frame(width: DS.s(26), height: DS.s(26))
                .background(DS.well, in: .rect(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(DS.font(13, .medium))
                        .foregroundStyle(DS.text)
                        .lineLimit(1)
                    if item.kind == .webPage {
                        if item.isVisible {
                            Tag("显示中", color: DS.toggle)
                        } else if item.neverSuspend {
                            Tag("免休眠", color: DS.warning)
                        }
                    }
                }

                Text("\(item.kind.label)\(detailPart) · PID \(item.pid)")
                    .font(DS.font(11))
                    .foregroundStyle(DS.textTertiary)
                    .lineLimit(1)

                GeometryReader { geo in
                    let width = barRatio > 0 ? max(3, geo.size.width * barRatio) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(DS.well)
                        if width > 0 {
                            Capsule().fill(iconColor).frame(width: width)
                        }
                    }
                }
                .frame(height: 3)
                .padding(.top, 1)
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 2) {
                Text(SystemResourceFormat.memory(item.memoryBytes))
                    .font(DS.font(12.5, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(DS.text)
                Text("CPU \(SystemResourceFormat.cpu(item.cpuUsage))")
                    .font(DS.font(11))
                    .monospacedDigit()
                    .foregroundStyle(DS.textSecondary)
            }

            let canManualSuspend = item.kind == .webPage && !item.sessionIDs.isEmpty
            if canManualSuspend || onClose != nil {
                HStack(spacing: 2) {
                    if canManualSuspend {
                        Button(action: onSuspend) {
                            Image(systemName: "moon.zzz")
                                .font(DS.font(12))
                        }
                        .buttonStyle(.dsGhost)
                        .help("立即休眠释放内存")
                    }
                    if let onClose {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(DS.font(12))
                        }
                        .buttonStyle(.dsGhost)
                        .help("关闭网页")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var iconName: String {
        switch item.kind {
        case .mainApp: "macwindow"
        case .webPage: "globe"
        case .childProcess: "terminal"
        }
    }

    private var iconColor: Color {
        switch item.kind {
        case .mainApp: DS.brand
        case .webPage: DS.toggle
        case .childProcess: DS.textSecondary
        }
    }
}

private struct ResourceMeterRow: View {
    let label: String
    let valueText: String
    let ratio: Double
    let tint: Color

    var body: some View {
        let clamped = min(1, max(0, ratio))
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(label)
                    .font(DS.font(11.5))
                    .foregroundStyle(DS.textSecondary)
                Spacer(minLength: 4)
                Text(valueText)
                    .font(DS.font(12, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(DS.text)
                    .lineLimit(1)
            }
            GeometryReader { geo in
                let width = clamped > 0 ? max(4, geo.size.width * clamped) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(DS.well)
                    if width > 0 {
                        Capsule().fill(tint).frame(width: width)
                    }
                }
            }
            .frame(height: 4)
        }
    }
}

/// 侧栏左下角紧凑行：今日下班倒计时、钉钉打卡状态与打卡时间、进度细线及快捷详情/加班弹窗入口。
private struct TodayStatusRow: View {
    let app: AppModel
    let isVisible: Bool
    @State private var showPopover = false
    @State private var hovering = false

    var body: some View {
        let _ = app.now
        let now = Date()
        let cal = app.workCalendar
        let info = cal.dayInfo(now)
        let ot = cal.overtimeHours(on: now)
        let hasSchedule = cal.hasActiveWorkSchedule(on: now)
        let end = cal.effectiveWorkEnd(on: now)
        let clockIn = cal.clockIn(on: now)
        let clockOut = cal.clockOut(on: now)
        let isCountingDown = hasSchedule && end.map { $0 > now } == true
        let progress = isCountingDown ? (cal.workProgress(on: now) ?? 0) : 0

        Button {
            showPopover = true
        } label: {
            Group {
                if hasSchedule {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 5) {
                            Image(systemName: statusIconName(hasSchedule: true, isCountingDown: isCountingDown, ot: ot, hasClockIn: clockIn != nil))
                                .font(DS.font(11))
                                .foregroundStyle(statusIconColor(hasSchedule: true, isCountingDown: isCountingDown, ot: ot, hasClockIn: clockIn != nil))
                                .frame(width: DS.s(13))

                            Text(primaryText(info: info, hasSchedule: true, end: end, clockIn: clockIn, hasClockOut: clockOut != nil, now: now))
                                .font(DS.font(11.5, .medium))
                                .monospacedDigit()
                                .foregroundStyle(DS.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            Spacer(minLength: 4)

                            if ot > 0 {
                                overtimeBadge(ot)
                            } else if isCountingDown {
                                Text("\(Int((progress * 100).rounded()))%")
                                    .font(DS.font(10.5, .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(DS.textTertiary)
                                    .lineLimit(1)
                            }
                        }

                        HStack(spacing: 4) {
                            clockInBadge(cal: cal, clockIn: clockIn, now: now)
                            Spacer(minLength: 4)
                            clockOutBadge(cal: cal, clockOut: clockOut, isCountingDown: isCountingDown, ot: ot, now: now)
                        }
                        .font(DS.font(10.5))
                        .monospacedDigit()
                        .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 5)
                    .padding(.bottom, 6)
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: statusIconName(hasSchedule: false, isCountingDown: false, ot: ot, hasClockIn: clockIn != nil))
                            .font(DS.font(11))
                            .foregroundStyle(statusIconColor(hasSchedule: false, isCountingDown: false, ot: ot, hasClockIn: clockIn != nil))
                            .frame(width: DS.s(13))

                        Text(primaryText(info: info, hasSchedule: false, end: end, clockIn: clockIn, hasClockOut: clockOut != nil, now: now))
                            .font(DS.font(11.5, .medium))
                            .monospacedDigit()
                            .foregroundStyle(clockIn != nil ? DS.text : DS.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        Spacer(minLength: 4)

                        Text("记加班")
                            .font(DS.font(10.5, .medium))
                            .foregroundStyle(clockIn != nil ? Color.purple : DS.textTertiary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: DS.s(28))
                }
            }
            .background(hovering ? DS.hover : .clear)
            .overlay(alignment: .bottom) {
                if isCountingDown {
                    GeometryReader { geo in
                        let width = progress > 0 ? max(3, geo.size.width * progress) : 0
                        ZStack(alignment: .leading) {
                            Rectangle().fill(DS.well.opacity(0.6))
                            if width > 0 {
                                Rectangle().fill(ot > 0 ? Color.purple : DS.brand).frame(width: width)
                            }
                        }
                    }
                    .frame(height: 2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onChange(of: isVisible) { _, visible in
            if !visible {
                showPopover = false
            }
        }
        .help(hasSchedule || clockIn != nil ? cal.scheduleText(on: now) : (info.name ?? "今天休息"))
        .popover(isPresented: $showPopover, arrowEdge: .trailing) {
            TodayDetailPopover(app: app, isPresented: $showPopover)
        }
        .contextMenu {
            Button("查看详情 / 设置加班…") {
                showPopover = true
            }
            if cal.isDingTalkEnabled {
                Button("同步今日打卡") {
                    Task { await cal.syncAttendance(for: now) }
                }
                .disabled(cal.isSyncingAttendance)
            }
            Divider()
            Button("隐藏下班时间") {
                app.settings[AppKeys.sidebarShowOffWork] = false
            }
        }
    }

    private func statusIconName(hasSchedule: Bool, isCountingDown: Bool, ot: Double, hasClockIn: Bool) -> String {
        if hasSchedule {
            if isCountingDown {
                return ot > 0 ? "moon.fill" : "clock"
            }
            return "checkmark.circle.fill"
        }
        return hasClockIn ? "clock.badge.checkmark" : "cup.and.saucer"
    }

    private func statusIconColor(hasSchedule: Bool, isCountingDown: Bool, ot: Double, hasClockIn: Bool) -> Color {
        if hasSchedule {
            if isCountingDown {
                return ot > 0 ? .purple : DS.brand
            }
            return DS.success
        }
        return hasClockIn ? DS.success : DS.textTertiary
    }

    private func primaryText(
        info: DayInfo,
        hasSchedule: Bool,
        end: Date?,
        clockIn: Date?,
        hasClockOut: Bool,
        now: Date
    ) -> String {
        if hasSchedule {
            if let end, end > now {
                return "距下班 \(countdown(to: end, from: now))"
            }
            return hasClockOut ? "已下班打卡" : "已下班"
        }
        if let clockIn {
            return "已打卡 \(WorkCalendar.hmText(clockIn))"
        }
        return info.name ?? "今天休息"
    }

    private func overtimeBadge(_ ot: Double) -> some View {
        Text("+\(WorkCalendar.hoursText(ot))h")
            .font(DS.font(10, .medium))
            .monospacedDigit()
            .foregroundStyle(.purple)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color.purple.opacity(0.12), in: .capsule)
            .overlay { Capsule().strokeBorder(Color.purple.opacity(0.35)) }
            .lineLimit(1)
    }

    @ViewBuilder
    private func clockInBadge(cal: WorkCalendar, clockIn: Date?, now: Date) -> some View {
        if let clockIn {
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                    .font(DS.font(9.5))
                    .foregroundStyle(DS.success)
                Text("已打卡 \(WorkCalendar.hmText(clockIn))")
                    .foregroundStyle(DS.textSecondary)
            }
        } else if cal.isDingTalkEnabled {
            if cal.isSyncingAttendance {
                Text("同步打卡中…")
                    .foregroundStyle(DS.textTertiary)
            } else if cal.attendanceIssue != nil {
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.circle")
                        .font(DS.font(9.5))
                        .foregroundStyle(DS.warning)
                    Text("同步异常")
                        .foregroundStyle(DS.warning)
                }
            } else {
                HStack(spacing: 3) {
                    Image(systemName: "circle.dashed")
                        .font(DS.font(9.5))
                        .foregroundStyle(DS.warning)
                    Text("未打卡")
                        .foregroundStyle(DS.warning)
                }
            }
        } else {
            Text("上班 \(cal.onWorkTimeText(on: now))")
                .foregroundStyle(DS.textTertiary)
        }
    }

    @ViewBuilder
    private func clockOutBadge(cal: WorkCalendar, clockOut: Date?, isCountingDown: Bool, ot: Double, now: Date) -> some View {
        if let clockOut {
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                    .font(DS.font(9.5))
                    .foregroundStyle(DS.success)
                Text("下班 \(WorkCalendar.hmText(clockOut))")
                    .foregroundStyle(DS.success)
            }
        } else if !isCountingDown && cal.isDingTalkEnabled {
            Text("未打下班卡")
                .foregroundStyle(DS.warning)
        } else if let endText = cal.offWorkTimeText(on: now) {
            Text("下班 \(endText)")
                .foregroundStyle(ot > 0 ? Color.purple : DS.textTertiary)
        }
    }
}

private struct TodayDetailPopover: View {
    let app: AppModel
    @Binding var isPresented: Bool

    var body: some View {
        let _ = app.now
        let now = Date()
        let cal = app.workCalendar
        let info = cal.dayInfo(now)
        let ot = cal.overtimeHours(on: now)
        let hasSchedule = cal.hasActiveWorkSchedule(on: now)
        let end = cal.effectiveWorkEnd(on: now)
        let clockIn = cal.clockIn(on: now)
        let clockOut = cal.clockOut(on: now)
        let hasClockIn = clockIn != nil

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if info.isWorkday {
                        Text("今天上班")
                            .font(DS.font(12))
                            .foregroundStyle(DS.textSecondary)
                    } else {
                        Text(ot > 0 ? "\(info.name ?? "周末")加班" : (info.name ?? "今天休息"))
                            .font(DS.font(12))
                            .foregroundStyle(DS.textSecondary)
                    }

                    Spacer(minLength: 4)

                    if ot > 0 {
                        Tag("加班 +\(WorkCalendar.hoursText(ot))h", color: .purple)
                    }
                    if hasClockIn {
                        Tag("已打卡", color: DS.success)
                    } else if cal.isDingTalkEnabled && hasSchedule {
                        Tag(cal.attendanceIssue != nil ? "同步异常" : "未打卡", color: DS.warning)
                    }

                    if cal.isDingTalkEnabled {
                        Button {
                            Task { await cal.syncAttendance(for: now) }
                        } label: {
                            if cal.isSyncingAttendance {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(DS.font(11))
                                    .foregroundStyle(DS.textTertiary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(cal.isSyncingAttendance)
                        .help("同步今日钉钉考勤打卡")
                    }
                }

                if hasSchedule {
                    if let end, end > now {
                        let progress = cal.workProgress(on: now) ?? 0
                        let accent: Color = ot > 0 ? .purple : DS.brand
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("距下班 \(remainingTimeText(to: end, from: now))")
                                .font(DS.font(16, .semibold))
                                .monospacedDigit()
                                .foregroundStyle(DS.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 4)
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(DS.font(12, .semibold))
                                .monospacedDigit()
                                .foregroundStyle(accent)
                        }
                        GeometryReader { geo in
                            let width = progress > 0 ? max(4, geo.size.width * progress) : 0
                            ZStack(alignment: .leading) {
                                Capsule().fill(DS.well)
                                if width > 0 {
                                    Capsule().fill(accent).frame(width: width)
                                }
                            }
                        }
                        .frame(height: 4)
                    } else {
                        Text("已下班，辛苦了")
                            .font(DS.font(16, .semibold))
                            .foregroundStyle(DS.text)
                    }

                    HStack(spacing: 4) {
                        Text("上班 \(cal.onWorkTimeText(on: now))")
                            .font(DS.font(11.5).monospacedDigit())
                            .foregroundStyle(DS.textSecondary)
                        Spacer(minLength: 4)
                        if let clockOut {
                            Text("已下班打卡 \(WorkCalendar.hmText(clockOut))")
                                .font(DS.font(11.5, .medium).monospacedDigit())
                                .foregroundStyle(DS.success)
                        } else if let endText = cal.offWorkTimeText(on: now) {
                            Text("下班 \(endText)")
                                .font(DS.font(11.5).monospacedDigit())
                                .foregroundStyle(ot > 0 ? Color.purple : DS.textSecondary)
                        }
                    }
                } else if let clockIn {
                    Text("已打卡 \(WorkCalendar.hmText(clockIn))")
                        .font(DS.font(16, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(DS.text)
                    Text("休息日尚未设置加班时长，可在下方快速设置")
                        .font(DS.font(11.5))
                        .foregroundStyle(DS.textTertiary)
                } else {
                    Text("好好休息")
                        .font(DS.font(16, .semibold))
                        .foregroundStyle(DS.text)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider().overlay(DS.border)

            DSOvertimeEditorView(workCalendar: cal, date: now, compact: true) {
                isPresented = false
            }
        }
        .frame(width: DS.s(316))
        .background(DS.canvas)
        .id(app.fontScale)
        .environment(\.locale, CN.locale)
    }
}
