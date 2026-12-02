import AppKit
import IronBowlKit
import SwiftUI

struct LocalServicesView: View {
    @Bindable var model: DevToolsModel
    @State private var logQuery = ""
    @State private var autoScrollBottom = true
    @State private var deletingService: LocalServiceConfig?

    private var selectedService: LocalServiceConfig? {
        if let id = model.selectedServiceID,
           let matched = model.localServices.first(where: { $0.id == id }) {
            return matched
        }
        return model.localServices.first
    }

    var body: some View {
        HStack(spacing: 0) {
            leftServiceList
                .frame(width: DS.s(316))
                .background(DS.sidebar)

            Rectangle().fill(DS.border).frame(width: 1)

            rightConsolePane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DS.canvas)
        }
        .alert("删除本地服务配置？", isPresented: Binding(
            get: { deletingService != nil },
            set: { if !$0 { deletingService = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let svc = deletingService {
                    Task { await model.deleteService(id: svc.id) }
                }
                deletingService = nil
            }
            Button("取消", role: .cancel) { deletingService = nil }
        } message: {
            Text("将删除服务「\(deletingService?.name ?? "")」的启动配置（若正在运行会先安全停止）。")
        }
    }

    private var leftServiceList: some View {
        VStack(spacing: 10) {
            HStack {
                Text("已配置服务 (\(model.localServices.count))")
                    .font(DS.sectionTitle)
                Spacer()
                let activeCount = model.activeServiceCount
                if activeCount > 0 {
                    Text("\(activeCount) 运行中")
                        .font(DS.font(11, .medium).monospacedDigit())
                        .foregroundStyle(DS.success)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(DS.success.opacity(0.12), in: .capsule)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            if model.localServices.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "play.square.stack")
                        .font(DS.font(26))
                        .foregroundStyle(DS.textTertiary)
                    Text("还没有本地服务")
                        .font(DS.rowTitle)
                    Text("添加常用前端/后端项目启动命令，支持一键启停、自动识别 package.json 与实时日志。")
                        .font(DS.caption)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    Button("添加本地服务") {
                        openNewServiceEditor()
                    }
                    .buttonStyle(.dsPrimary)
                    .padding(.top, 4)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.localServices) { service in
                            serviceRowCard(service)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
                }
            }
        }
    }

    private func serviceRowCard(_ service: LocalServiceConfig) -> some View {
        let rt = model.serviceManager.runtime(for: service.id)
        let isSelected = selectedService?.id == service.id
        let occupant = !rt.status.isActive ? model.portOccupant(for: service) : nil
        let statusColor: Color = {
            switch rt.status {
            case .running: DS.success
            case .starting, .stopping: DS.brand
            case .failed: DS.danger
            case .stopped: DS.textTertiary
            }
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(service.name)
                    .font(DS.font(13.5, .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let port = service.expectedPort {
                    Text(":\(port)")
                        .font(DS.mono(11.5))
                        .foregroundStyle(rt.status.isActive ? DS.success : DS.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(DS.well, in: .capsule)
                }
            }

            Text(service.command)
                .font(DS.mono(11.5))
                .foregroundStyle(DS.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)

            if let occupant {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(DS.font(10.5))
                        .foregroundStyle(DS.warning)
                    Text("端口 :\(occupant.port) 已被 \(occupant.processName) (PID \(occupant.pid)) 占用")
                        .font(DS.font(11))
                        .foregroundStyle(DS.warning)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 6) {
                if rt.status.isActive {
                    Button {
                        Task { await model.serviceManager.stop(serviceID: service.id) }
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                    }
                    .buttonStyle(.dsSecondary)

                    Button {
                        Task { await model.serviceManager.restart(service) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.dsGhost)
                    .help("重启服务")
                } else if let occupant {
                    Button {
                        Task { await model.serviceManager.killOccupantAndStart(service, occupantPID: occupant.pid) }
                    } label: {
                        Label("释放并启动", systemImage: "bolt.fill")
                    }
                    .buttonStyle(.dsSecondary)
                } else {
                    Button {
                        model.selectedServiceID = service.id
                        Task { await model.serviceManager.start(service) }
                    } label: {
                        Label("启动", systemImage: "play.fill")
                    }
                    .buttonStyle(.dsSecondary)
                }

                Spacer(minLength: 4)

                if let port = service.expectedPort {
                    Button {
                        if let url = URL(string: "http://127.0.0.1:\(port)") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Image(systemName: "safari")
                    }
                    .buttonStyle(.dsGhost)
                    .help("在浏览器打开 http://127.0.0.1:\(port)")
                }

                Button {
                    model.editingServiceDraft = DevToolsModel.LocalServiceDraft(
                        existingID: service.id,
                        name: service.name,
                        workingDirectory: service.workingDirectory,
                        command: service.command,
                        expectedPortText: service.expectedPort.map(String.init) ?? "",
                        envText: service.envText
                    )
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.dsGhost)
                .help("编辑配置")

                Button {
                    deletingService = service
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.dsGhost)
                .help("删除服务")
            }
        }
        .padding(11)
        .background(isSelected ? DS.selected : DS.card, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? DS.borderStrong : DS.border)
        }
        .contentShape(.rect(cornerRadius: 10))
        .onTapGesture {
            model.selectedServiceID = service.id
        }
    }

    @ViewBuilder
    private var rightConsolePane: some View {
        if let service = selectedService {
            let rt = model.serviceManager.runtime(for: service.id)
            let filteredLogs = filteredLines(from: rt.logs)

            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text(service.name)
                            .font(DS.sectionTitle)
                        statusBadge(rt.status)
                        if let pid = rt.status.runningPID, pid > 0 {
                            Text("PID \(pid)")
                                .font(DS.mono(11.5))
                                .foregroundStyle(DS.textSecondary)
                        }
                        Spacer()

                        Button {
                            model.revealDirectory(service.workingDirectory)
                        } label: {
                            Label("访达", systemImage: "folder")
                        }
                        .buttonStyle(.dsGhost)

                        Button("复制日志") {
                            let text = rt.logs.map(\.text).joined(separator: "\n")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }
                        .buttonStyle(.dsGhost)
                        .disabled(rt.logs.isEmpty)

                        Button("清空") {
                            model.serviceManager.clearLogs(serviceID: service.id)
                        }
                        .buttonStyle(.dsGhost)
                        .disabled(rt.logs.isEmpty)
                    }

                    HStack(spacing: 10) {
                        Text("\(service.workingDirectory)  $  \(service.command)")
                            .font(DS.mono(11.5))
                            .foregroundStyle(DS.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)

                        Spacer()

                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(DS.font(11))
                                .foregroundStyle(DS.textTertiary)
                            TextField("筛选日志", text: $logQuery)
                                .textFieldStyle(.plain)
                                .font(DS.caption)
                                .frame(width: 150)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: DS.s(26))
                        .background(DS.well, in: .rect(cornerRadius: 6))

                        Toggle("自动滚底", isOn: $autoScrollBottom)
                            .toggleStyle(.checkbox)
                            .font(DS.caption)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

                Divider().overlay(DS.border)

                if filteredLogs.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "terminal")
                            .font(DS.font(24))
                            .foregroundStyle(DS.textTertiary)
                        Text(rt.logs.isEmpty ? "点击左侧「启动」开始运行并捕获实时输出" : "没有匹配「\(logQuery)」的日志行")
                            .font(DS.caption)
                            .foregroundStyle(DS.textSecondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(filteredLogs) { line in
                                    Text(line.text)
                                        .font(DS.mono(12))
                                        .foregroundStyle(logColor(for: line.stream))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id(line.id)
                                }
                            }
                            .padding(14)
                        }
                        .background(DS.well.opacity(0.45))
                        .onChange(of: filteredLogs.last?.id) { _, lastID in
                            if autoScrollBottom, let lastID {
                                proxy.scrollTo(lastID, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "terminal")
                    .font(DS.font(28))
                    .foregroundStyle(DS.textTertiary)
                Text("选择或新建一个本地服务")
                    .font(DS.rowTitle)
                Text("也可以到「端口管家」对已有运行进程点击「存为服务」快速收录。")
                    .font(DS.caption)
                    .foregroundStyle(DS.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func filteredLines(from lines: [LocalServiceLogLine]) -> [LocalServiceLogLine] {
        let q = logQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return lines }
        return lines.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    private func logColor(for stream: LocalServiceLogLine.Stream) -> Color {
        switch stream {
        case .stdout: DS.text
        case .stderr: DS.warning
        case .system: DS.brand
        }
    }

    private func statusBadge(_ status: LocalServiceStatus) -> some View {
        let color: Color = {
            switch status {
            case .running: DS.success
            case .starting, .stopping: DS.brand
            case .failed: DS.danger
            case .stopped: DS.textSecondary
            }
        }()
        return Text(status.label)
            .font(DS.font(11, .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: .capsule)
    }

    private func openNewServiceEditor() {
        let defaultDir = model.effectiveDevDirectoryPaths.first ?? ""
        model.editingServiceDraft = DevToolsModel.LocalServiceDraft(
            existingID: nil,
            name: "",
            workingDirectory: defaultDir,
            command: "",
            expectedPortText: "",
            envText: ""
        )
    }
}

struct LocalServiceEditorSheet: View {
    @Bindable var model: DevToolsModel
    let draft: DevToolsModel.LocalServiceDraft
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var workingDirectory: String
    @State private var command: String
    @State private var expectedPortText: String
    @State private var envText: String
    @State private var suggestions: [LocalServiceSuggestion] = []
    @State private var errorMessage: String?

    init(model: DevToolsModel, draft: DevToolsModel.LocalServiceDraft) {
        self.model = model
        self.draft = draft
        _name = State(initialValue: draft.name)
        _workingDirectory = State(initialValue: draft.workingDirectory)
        _command = State(initialValue: draft.command)
        _expectedPortText = State(initialValue: draft.expectedPortText)
        _envText = State(initialValue: draft.envText)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(draft.existingID == nil ? "添加本地服务" : "编辑本地服务")
                    .font(DS.pageTitle)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.dsGhost)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .background(DS.canvas)

            Divider().overlay(DS.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let errorMessage {
                        DSBanner(.danger, errorMessage)
                    }

                    DSSection("服务启动配置") {
                        DSRow("服务名称") {
                            TextField("", text: $name, prompt: Text("例如：前端 Admin、订单后端"))
                                .textFieldStyle(.ds)
                                .frame(width: 300)
                        }

                        DSBlockRow {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("工作目录").font(DS.rowTitle)
                                    Spacer()
                                    Button("选择目录…") { pickDirectory() }
                                        .buttonStyle(.dsSecondary)
                                    Button("自动识别项目命令") { detectFromDirectory() }
                                        .buttonStyle(.dsSecondary)
                                        .disabled(workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                                TextField("", text: $workingDirectory, prompt: Text("/Users/.../project"))
                                    .textFieldStyle(.ds)
                                    .font(DS.mono(12.5))

                                if !suggestions.isEmpty {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 6) {
                                            ForEach(suggestions) { item in
                                                Button {
                                                    applySuggestion(item)
                                                } label: {
                                                    Text("\(item.command) (\(item.source))")
                                                        .font(DS.font(11.5))
                                                }
                                                .buttonStyle(.dsChip)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        DSBlockRow {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("启动命令").font(DS.rowTitle)
                                TextField("", text: $command, prompt: Text("例如：pnpm dev 或 go run ."))
                                    .textFieldStyle(.ds)
                                    .font(DS.mono(12.5))
                            }
                        }

                        DSRow("预期监听端口", description: "可选，用于检测端口冲突并提供快捷浏览器打开入口。") {
                            TextField("", text: $expectedPortText, prompt: Text("如 5173"))
                                .textFieldStyle(.ds)
                                .font(DS.mono(13))
                                .frame(width: 120)
                        }
                    }

                    DSSection("环境变量（可选）", footer: "每行一条 KEY=VALUE，支持 # 注释；启动时自动注入到子进程环境。") {
                        DSBlockRow {
                            TextEditor(text: $envText)
                                .font(DS.mono(12.5))
                                .scrollContentBackground(.hidden)
                                .frame(height: 92)
                                .padding(8)
                                .background(DS.well, in: .rect(cornerRadius: 8))
                        }
                    }
                }
                .padding(22)
            }
            .background(DS.groupBackground)

            Divider().overlay(DS.border)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.dsSecondary)
                Button("保存") { save() }
                    .buttonStyle(.dsPrimary)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(DS.canvas)
        }
        .frame(width: DS.s(620), height: DS.s(560))
        .onAppear {
            if !workingDirectory.isEmpty {
                suggestions = LocalServiceDetector.detectSuggestions(in: workingDirectory)
            }
        }
    }

    private func pickDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "设为服务目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        workingDirectory = url.path
        detectFromDirectory()
    }

    private func detectFromDirectory() {
        let found = LocalServiceDetector.detectSuggestions(in: workingDirectory)
        suggestions = found
        if let first = found.first {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = first.name
            }
            if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                command = first.command
            }
            if expectedPortText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let p = first.expectedPort {
                expectedPortText = String(p)
            }
        }
    }

    private func applySuggestion(_ item: LocalServiceSuggestion) {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = item.name
        }
        command = item.command
        if let p = item.expectedPort {
            expectedPortText = String(p)
        }
    }

    private func save() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDir = PortDirectoryMatcher.normalizePath(workingDirectory)
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            errorMessage = "请填写服务名称。"
            return
        }
        guard !cleanDir.isEmpty else {
            errorMessage = "请选择或填写工作目录。"
            return
        }
        guard !cleanCmd.isEmpty else {
            errorMessage = "请填写启动命令。"
            return
        }

        let trimmedPort = expectedPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedPort: Int?
        if !trimmedPort.isEmpty {
            guard let p = Int(trimmedPort), (1...65535).contains(p) else {
                errorMessage = "预期端口号必须是 1–65535 之间的整数。"
                return
            }
            parsedPort = p
        }

        let existing = draft.existingID.flatMap { id in model.localServices.first { $0.id == id } }
        let config = LocalServiceConfig(
            id: existing?.id ?? UUID().uuidString,
            name: cleanName,
            workingDirectory: cleanDir,
            command: cleanCmd,
            expectedPort: parsedPort,
            envText: envText,
            createdAt: existing?.createdAt ?? Date(),
            updatedAt: Date()
        )
        model.saveService(config)
        dismiss()
    }
}
