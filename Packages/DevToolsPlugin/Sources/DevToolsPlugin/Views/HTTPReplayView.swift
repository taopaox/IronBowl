import AppKit
import IronBowlKit
import SwiftUI

struct HTTPReplayView: View {
    @Bindable var model: DevToolsModel
    let onSendToDiff: (_ left: String, _ right: String, _ prettyJSON: Bool) -> Void
    let onSendToJWT: (_ token: String) -> Void

    enum SidebarTab: String, CaseIterable, Hashable {
        case saved = "收藏"
        case history = "最近历史"
    }

    enum RequestPartTab: String, CaseIterable, Hashable {
        case headers = "Headers"
        case body = "Body"
        case options = "选项"
    }

    enum ResponsePartTab: String, CaseIterable, Hashable {
        case body = "响应正文"
        case headers = "响应头"
    }

    @State private var sidebarTab: SidebarTab = .saved
    @State private var requestTab: RequestPartTab = .headers
    @State private var responseTab: ResponsePartTab = .body
    @State private var showRawResponse = false
    @State private var showCurlImportSheet = false
    @State private var curlImportText = ""
    @State private var showEnvPopover = false
    @State private var showSaveSheet = false
    @State private var saveNameDraft = ""

    private var clipboardCurls: [ClipboardHistoryItem] {
        model.context.clipboard.items.filter { item in
            let lower = item.content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lower.hasPrefix("curl ") || lower.hasPrefix("$ curl ")
        }
        .prefix(12)
        .map { $0 }
    }

    var body: some View {
        HStack(spacing: 0) {
            leftSidebar
                .frame(width: DS.s(252))
                .background(DS.sidebar)

            Rectangle().fill(DS.border).frame(width: 1)

            rightWorkspace
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DS.canvas)
        }
        .sheet(isPresented: $showCurlImportSheet) {
            curlImportSheet
        }
        .sheet(isPresented: $showSaveSheet) {
            saveRequestSheet
        }
    }

    // MARK: - 左侧历史与收藏

    private var leftSidebar: some View {
        VStack(spacing: 10) {
            DSTabs(
                selection: $sidebarTab,
                options: [
                    (.saved, "收藏 (\(model.httpSavedRequests.count))"),
                    (.history, "历史 (\(model.httpRecentHistory.count))"),
                ]
            )
            .padding(.horizontal, 12)
            .padding(.top, 12)

            if sidebarTab == .saved {
                if model.httpSavedRequests.isEmpty {
                    emptyListPlaceholder(
                        icon: "bookmark",
                        title: "暂无收藏请求",
                        subtitle: "调试满意后可点「收藏请求」，下次一键重放。"
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(model.httpSavedRequests) { item in
                                savedRequestRow(item)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 12)
                    }
                }
            } else {
                if model.httpRecentHistory.isEmpty {
                    emptyListPlaceholder(
                        icon: "clock",
                        title: "暂无重放记录",
                        subtitle: "发送请求后将自动保存最近 30 条记录。"
                    )
                } else {
                    HStack {
                        Spacer()
                        Button("清空历史") {
                            model.httpRecentHistory = []
                        }
                        .buttonStyle(.dsGhost)
                        .font(DS.caption)
                    }
                    .padding(.horizontal, 12)

                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(model.httpRecentHistory) { item in
                                historyRow(item)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 12)
                    }
                }
            }
        }
    }

    private func emptyListPlaceholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: icon)
                .font(DS.font(22))
                .foregroundStyle(DS.textTertiary)
            Text(title)
                .font(DS.caption.weight(.medium))
            Text(subtitle)
                .font(DS.font(11.5))
                .foregroundStyle(DS.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
            Spacer()
        }
    }

    private func savedRequestRow(_ req: HTTPReplayRequest) -> some View {
        let isCurrent = model.httpRequest.id == req.id
        return HStack(spacing: 8) {
            methodPill(req.method)
            VStack(alignment: .leading, spacing: 2) {
                Text(req.displayName)
                    .font(DS.font(12.5, .medium))
                    .lineLimit(1)
                Text(req.urlString)
                    .font(DS.mono(10.5))
                    .foregroundStyle(DS.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Button {
                model.deleteSavedHTTPRequest(id: req.id)
            } label: {
                Image(systemName: "xmark")
                    .font(DS.font(10))
                    .foregroundStyle(DS.textTertiary)
            }
            .buttonStyle(.plain)
            .help("移除收藏")
        }
        .padding(8)
        .background(isCurrent ? DS.selected : DS.card, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(isCurrent ? DS.borderStrong : DS.border)
        }
        .contentShape(.rect(cornerRadius: 8))
        .onTapGesture {
            model.httpRequest = req
            model.httpErrorMessage = nil
        }
    }

    private func historyRow(_ item: HTTPReplayHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                methodPill(item.request.method)
                if let code = item.statusCode {
                    Text("\(code)")
                        .font(DS.font(10.5, .semibold).monospacedDigit())
                        .foregroundStyle(statusColor(code))
                } else if item.errorMessage != nil {
                    Text("失败")
                        .font(DS.font(10.5, .medium))
                        .foregroundStyle(DS.danger)
                }
                Spacer()
                if let ms = item.durationMs {
                    Text("\(ms)ms")
                        .font(DS.mono(10.5))
                        .foregroundStyle(DS.textTertiary)
                }
            }
            Text(item.request.urlString)
                .font(DS.mono(11))
                .foregroundStyle(DS.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(8)
        .background(DS.card, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(DS.border) }
        .contentShape(.rect(cornerRadius: 8))
        .onTapGesture {
            model.httpRequest = item.request
            model.httpErrorMessage = nil
        }
    }

    // MARK: - 右侧请求与响应工作区

    private var rightWorkspace: some View {
        VStack(spacing: 0) {
            topRequestBar
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

            Divider().overlay(DS.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let banner = model.httpStatusMessage {
                        DSBanner(.success, banner)
                    } else if let err = model.httpErrorMessage {
                        DSBanner(.danger, err)
                    }

                    requestEditorCard
                    responseSection
                }
                .padding(18)
            }
        }
    }

    private var topRequestBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                DSPicker(
                    selection: $model.httpRequest.method,
                    options: HTTPReplayMethod.allCases.map { DSPickerOption($0, title: $0.rawValue) },
                    width: 108
                )

                TextField("输入 URL 或直接粘贴 curl 命令，如 https://api.example.com/v1/users", text: $model.httpRequest.urlString)
                    .textFieldStyle(.ds)
                    .font(DS.mono(13))
                    .onSubmit {
                        Task { await sendOrImportFromURLField() }
                    }

                Button {
                    Task { await sendOrImportFromURLField() }
                } label: {
                    if model.isSendingHTTP {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("发送中")
                        }
                    } else {
                        Label("发送", systemImage: "paperplane.fill")
                    }
                }
                .buttonStyle(.dsPrimary)
                .disabled(model.isSendingHTTP || model.httpRequest.urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }

            HStack(spacing: 8) {
                Button {
                    if let clip = NSPasteboard.general.string(forType: .string),
                       clip.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("curl") {
                        model.importCurl(clip)
                    } else {
                        curlImportText = NSPasteboard.general.string(forType: .string) ?? ""
                        showCurlImportSheet = true
                    }
                } label: {
                    Label("导入 cURL", systemImage: "terminal")
                }
                .buttonStyle(.dsSecondary)

                if !clipboardCurls.isEmpty {
                    Menu {
                        ForEach(clipboardCurls) { item in
                            Button {
                                model.importCurl(item.content)
                            } label: {
                                Text(item.displayTitle)
                                    .lineLimit(1)
                            }
                        }
                    } label: {
                        Label("剪贴板 cURL (\(clipboardCurls.count))", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.dsSecondary)
                }

                Button("复制为 cURL") {
                    let cmd = CurlParser.format(model.httpRequest)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(cmd, forType: .string)
                    model.httpStatusMessage = "已将当前请求复制为 cURL 命令"
                }
                .buttonStyle(.dsSecondary)

                Button("收藏请求") {
                    saveNameDraft = model.httpRequest.displayName
                    showSaveSheet = true
                }
                .buttonStyle(.dsSecondary)

                Spacer()

                Button {
                    showEnvPopover.toggle()
                } label: {
                    let enabledCount = model.httpEnvVariables.count { $0.isEnabled && !$0.key.isEmpty }
                    Label(enabledCount > 0 ? "环境变量 (\(enabledCount))" : "环境变量", systemImage: "curlybraces")
                }
                .buttonStyle(.dsSecondary)
                .popover(isPresented: $showEnvPopover, arrowEdge: .bottom) {
                    envVariablesPopover
                }
            }
        }
    }

    private var requestEditorCard: some View {
        DSCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    DSTabs(
                        selection: $requestTab,
                        options: [
                            (.headers, "Headers (\(model.httpRequest.headers.count { $0.isEnabled }))"),
                            (.body, model.httpRequest.body.isEmpty ? "Body" : "Body •"),
                            (.options, "选项"),
                        ]
                    )
                    Spacer()

                    if let bearer = model.bearerTokenInRequest {
                        Button {
                            onSendToJWT(bearer)
                        } label: {
                            Label("解析 Bearer JWT", systemImage: "key.viewfinder")
                        }
                        .buttonStyle(.dsGhost)
                    }
                }

                switch requestTab {
                case .headers:
                    headersEditor
                case .body:
                    bodyEditor
                case .options:
                    optionsEditor
                }
            }
        }
    }

    private var headersEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.httpRequest.headers.isEmpty {
                Text("暂无请求头")
                    .font(DS.caption)
                    .foregroundStyle(DS.textSecondary)
            } else {
                ForEach($model.httpRequest.headers) { $header in
                    HStack(spacing: 8) {
                        Toggle("", isOn: $header.isEnabled)
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        TextField("Header Name", text: $header.name)
                            .textFieldStyle(.ds)
                            .font(DS.mono(12))
                            .frame(width: 210)
                        TextField("Header Value (支持 {{变量}})", text: $header.value)
                            .textFieldStyle(.ds)
                            .font(DS.mono(12))
                        Button {
                            model.httpRequest.headers.removeAll { $0.id == header.id }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(DS.danger)
                        }
                        .buttonStyle(.dsGhost)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    model.httpRequest.headers.append(HTTPHeaderEntry(name: "", value: ""))
                } label: {
                    Label("新增 Header", systemImage: "plus")
                }
                .buttonStyle(.dsSecondary)

                Button("JSON Content-Type") {
                    if !model.httpRequest.headers.contains(where: { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }) {
                        model.httpRequest.headers.append(HTTPHeaderEntry(name: "Content-Type", value: "application/json"))
                    }
                }
                .buttonStyle(.dsGhost)
            }
        }
    }

    private var bodyEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("请求体（支持 {{变量}} 替换；GET / HEAD 请求发送时自动忽略正文）")
                    .font(DS.caption)
                    .foregroundStyle(DS.textSecondary)
                Spacer()
                Button("格式化 JSON") {
                    if let formatted = HTTPReplayEngine.formatJSONString(model.httpRequest.body) {
                        model.httpRequest.body = formatted
                    }
                }
                .buttonStyle(.dsGhost)
                .disabled(HTTPReplayEngine.formatJSONString(model.httpRequest.body) == nil)
            }

            TextEditor(text: $model.httpRequest.body)
                .font(DS.mono(12.5))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 110, maxHeight: 200)
                .padding(8)
                .background(DS.well, in: .rect(cornerRadius: 8))
        }
    }

    private var optionsEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Text("超时时间")
                    .font(DS.body)
                DSStepper(intValue: $model.httpRequest.timeoutSeconds, in: 5...300, step: 5) { "\($0) 秒" }
            }
            Toggle("自动跟随 HTTP 重定向 (3xx)", isOn: $model.httpRequest.followRedirects)
                .toggleStyle(.checkbox)
                .font(DS.body)
            Toggle("允许自签名 / 不受信任 HTTPS 证书（仅用于内网或本地测试）", isOn: $model.httpRequest.allowInsecureTLS)
                .toggleStyle(.checkbox)
                .font(DS.body)
        }
    }

    @ViewBuilder
    private var responseSection: some View {
        if let resp = model.httpResponse {
            DSCard(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text("\(resp.statusCode) \(resp.statusText)")
                            .font(DS.font(12.5, .semibold).monospacedDigit())
                            .foregroundStyle(statusColor(resp.statusCode))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(statusColor(resp.statusCode).opacity(0.12), in: .capsule)

                        Text("\(resp.durationMs) ms")
                            .font(DS.mono(12))
                            .foregroundStyle(DS.textSecondary)

                        Text(ByteCountFormatter.string(fromByteCount: Int64(resp.byteCount), countStyle: .file))
                            .font(DS.mono(12))
                            .foregroundStyle(DS.textSecondary)

                        Spacer()

                        if let prev = model.previousHTTPResponse {
                            Button {
                                onSendToDiff(prev.preferredBodyText, resp.preferredBodyText, resp.prettyJSONBody != nil)
                            } label: {
                                Label("与上次对比", systemImage: "arrow.left.arrow.right")
                            }
                            .buttonStyle(.dsSecondary)
                        }

                        Button("复制响应") {
                            let text = showRawResponse ? resp.bodyText : resp.preferredBodyText
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            model.httpStatusMessage = "已复制响应正文"
                        }
                        .buttonStyle(.dsSecondary)
                    }

                    HStack {
                        DSTabs(
                            selection: $responseTab,
                            options: [
                                (.body, "响应正文"),
                                (.headers, "响应头 (\(resp.headers.count))"),
                            ]
                        )
                        Spacer()
                        if responseTab == .body && resp.prettyJSONBody != nil {
                            Toggle("原始文本", isOn: $showRawResponse)
                                .toggleStyle(.checkbox)
                                .font(DS.caption)
                        }
                    }

                    if responseTab == .body {
                        let displayed = showRawResponse ? resp.bodyText : resp.preferredBodyText
                        ScrollView {
                            Text(displayed.isEmpty ? "(空响应体)" : displayed)
                                .font(DS.mono(12.5))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .frame(minHeight: 180, maxHeight: 380)
                        .background(DS.well, in: .rect(cornerRadius: 8))
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(resp.headers) { h in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(h.name)
                                        .font(DS.mono(12).weight(.semibold))
                                        .foregroundStyle(DS.text)
                                        .frame(width: 200, alignment: .leading)
                                    Text(h.value)
                                        .font(DS.mono(12))
                                        .foregroundStyle(DS.textSecondary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .padding(10)
                        .background(DS.well, in: .rect(cornerRadius: 8))
                    }
                }
            }
        } else {
            DSCard(padding: 20, dashed: true) {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .font(DS.font(22))
                        .foregroundStyle(DS.textTertiary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("准备就绪，按 ⌘↩ 发送请求")
                            .font(DS.rowTitle)
                        Text("支持从 Chrome DevTools 复制的 cURL 一键导入，自动美化 JSON 响应并支持前后两次响应 Diff。")
                            .font(DS.caption)
                            .foregroundStyle(DS.textSecondary)
                    }
                    Spacer()
                }
            }
        }
    }

    // MARK: - 弹窗与 Popover

    private var envVariablesPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("请求环境变量 ({{key}})")
                    .font(DS.sectionTitle)
                Spacer()
                Button {
                    var list = model.httpEnvVariables
                    list.append(HTTPEnvVariable(key: "", value: ""))
                    model.httpEnvVariables = list
                } label: {
                    Label("添加", systemImage: "plus")
                }
                .buttonStyle(.dsSecondary)
            }
            Text("在 URL、Header 值或 Body 中写入 {{key}}，发送时自动替换为对应值。")
                .font(DS.caption)
                .foregroundStyle(DS.textSecondary)

            Divider()

            if model.httpEnvVariables.isEmpty {
                Text("暂无环境变量")
                    .font(DS.caption)
                    .foregroundStyle(DS.textTertiary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.httpEnvVariables.indices, id: \.self) { idx in
                            let item = model.httpEnvVariables[idx]
                            HStack(spacing: 6) {
                                Toggle("", isOn: Binding(
                                    get: { item.isEnabled },
                                    set: { val in
                                        var list = model.httpEnvVariables
                                        list[idx].isEnabled = val
                                        model.httpEnvVariables = list
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()

                                TextField("key", text: Binding(
                                    get: { item.key },
                                    set: { val in
                                        var list = model.httpEnvVariables
                                        list[idx].key = val
                                        model.httpEnvVariables = list
                                    }
                                ))
                                .textFieldStyle(.ds)
                                .font(DS.mono(12))
                                .frame(width: 120)

                                TextField("value", text: Binding(
                                    get: { item.value },
                                    set: { val in
                                        var list = model.httpEnvVariables
                                        list[idx].value = val
                                        model.httpEnvVariables = list
                                    }
                                ))
                                .textFieldStyle(.ds)
                                .font(DS.mono(12))

                                Button {
                                    var list = model.httpEnvVariables
                                    list.remove(at: idx)
                                    model.httpEnvVariables = list
                                } label: {
                                    Image(systemName: "trash").foregroundStyle(DS.danger)
                                }
                                .buttonStyle(.dsGhost)
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(14)
        .frame(width: 440)
    }

    private var curlImportSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text("导入 cURL 命令")
                    .font(DS.pageTitle)
                Spacer()
                Button { showCurlImportSheet = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.dsGhost)
            }
            .padding(18)

            Divider().overlay(DS.border)

            VStack(alignment: .leading, spacing: 8) {
                Text("支持 Chrome / Safari「复制为 cURL」的多行命令、$'...' 转义与 Cookie / Authorization 头。")
                    .font(DS.caption)
                    .foregroundStyle(DS.textSecondary)
                TextEditor(text: $curlImportText)
                    .font(DS.mono(12.5))
                    .scrollContentBackground(.hidden)
                    .frame(height: 220)
                    .padding(8)
                    .background(DS.well, in: .rect(cornerRadius: 8))
            }
            .padding(18)

            Divider().overlay(DS.border)

            HStack {
                Button("读取剪贴板") {
                    curlImportText = NSPasteboard.general.string(forType: .string) ?? ""
                }
                .buttonStyle(.dsSecondary)
                Spacer()
                Button("取消") { showCurlImportSheet = false }
                    .buttonStyle(.dsSecondary)
                Button("解析并导入") {
                    model.importCurl(curlImportText)
                    showCurlImportSheet = false
                }
                .buttonStyle(.dsPrimary)
                .disabled(curlImportText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
        .frame(width: DS.s(580))
    }

    private var saveRequestSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("收藏当前请求")
                .font(DS.pageTitle)
            TextField("请求名称，如「查询用户信息」", text: $saveNameDraft)
                .textFieldStyle(.ds)
            HStack {
                Spacer()
                Button("取消") { showSaveSheet = false }
                    .buttonStyle(.dsSecondary)
                Button("保存") {
                    model.saveCurrentHTTPRequest(name: saveNameDraft)
                    showSaveSheet = false
                }
                .buttonStyle(.dsPrimary)
            }
        }
        .padding(20)
        .frame(width: DS.s(400))
    }

    // MARK: - 辅助

    private func sendOrImportFromURLField() async {
        let trimmed = model.httpRequest.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("curl ") || trimmed.lowercased().hasPrefix("$ curl ") {
            model.importCurl(trimmed)
            return
        }
        await model.sendHTTPRequest()
    }

    private func methodPill(_ method: HTTPReplayMethod) -> some View {
        Text(method.rawValue)
            .font(DS.mono(10.5).weight(.semibold))
            .foregroundStyle(methodColor(method))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(methodColor(method).opacity(0.12), in: .capsule)
    }

    private func methodColor(_ method: HTTPReplayMethod) -> Color {
        switch method {
        case .get, .head, .options: DS.success
        case .post: DS.brand
        case .put, .patch: DS.warning
        case .delete: DS.danger
        }
    }

    private func statusColor(_ code: Int) -> Color {
        switch code {
        case 200..<300: DS.success
        case 300..<400: DS.brand
        case 400..<500: DS.warning
        default: DS.danger
        }
    }
}
