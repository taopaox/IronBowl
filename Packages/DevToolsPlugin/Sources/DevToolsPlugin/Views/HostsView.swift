import AppKit
import IronBowlKit
import SwiftUI

struct HostsView: View {
    @Bindable var model: DevToolsModel

    enum RightTab: String, CaseIterable, Hashable {
        case editor = "编辑分组"
        case diff = "系统差异预览"
        case system = "当前 /etc/hosts"
    }

    @State private var rightTab: RightTab = .editor
    @State private var diffLines: [DiffLine] = []
    @State private var deletingProfile: HostsProfile?

    private var selectedProfile: HostsProfile? {
        if let id = model.selectedHostsProfileID,
           let found = model.hostsProfiles.first(where: { $0.id == id }) {
            return found
        }
        return model.hostsProfiles.first
    }

    private var selectedIndex: Int? {
        guard let id = selectedProfile?.id else { return nil }
        return model.hostsProfiles.firstIndex(where: { $0.id == id })
    }

    var body: some View {
        HStack(spacing: 0) {
            leftProfilesPane
                .frame(width: DS.s(288))
                .background(DS.sidebar)

            Rectangle().fill(DS.border).frame(width: 1)

            rightWorkspacePane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DS.canvas)
        }
        .onAppear {
            model.reloadSystemHosts()
        }
        .alert("删除 Hosts 分组？", isPresented: Binding(
            get: { deletingProfile != nil },
            set: { if !$0 { deletingProfile = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let p = deletingProfile {
                    model.deleteHostsProfile(id: p.id)
                }
                deletingProfile = nil
            }
            Button("取消", role: .cancel) { deletingProfile = nil }
        } message: {
            Text("确定删除分组「\(deletingProfile?.name ?? "")」吗？若该分组此前已写入系统，请再点击一次「应用到系统」完成清理。")
        }
    }

    // MARK: - 左侧分组列表

    private var leftProfilesPane: some View {
        let needsApply = model.hostsHasPendingChanges
        let enabledCount = model.hostsProfiles.count { $0.isEnabled }

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text("Hosts 分组")
                    .font(DS.sectionTitle)
                Spacer()
                Text(needsApply ? "待应用" : "已同步")
                    .font(DS.font(11, .medium))
                    .foregroundStyle(needsApply ? DS.warning : DS.success)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((needsApply ? DS.warning : DS.success).opacity(0.12), in: .capsule)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            if model.hostsProfiles.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "network.badge.shield.half.filled")
                        .font(DS.font(26))
                        .foregroundStyle(DS.textTertiary)
                    Text("暂无 Hosts 环境分组")
                        .font(DS.rowTitle)
                    Text("按「联调环境 / 测试环境 / 预发环境」分组管理映射规则，只改托管区块，绝不破坏系统原有记录。")
                        .font(DS.caption)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    Button("新建环境分组") {
                        model.createHostsProfile()
                    }
                    .buttonStyle(.dsPrimary)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.hostsProfiles) { profile in
                            profileRow(profile)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }

            if !model.hostsProfiles.isEmpty {
                Divider().overlay(DS.border)
                HStack(spacing: 8) {
                    Button("全部关闭（还原）") {
                        model.disableAllHostsProfiles()
                    }
                    .buttonStyle(.dsSecondary)
                    .disabled(enabledCount == 0)

                    Spacer()

                    Button {
                        rightTab = .system
                        model.reloadSystemHosts()
                    } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(.dsGhost)
                    .help("只读查看当前系统 /etc/hosts")
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    private func profileRow(_ profile: HostsProfile) -> some View {
        let isSelected = selectedProfile?.id == profile.id
        let parsed = HostsFileProcessor.parseEntries(from: profile.content, profileID: profile.id, profileName: profile.name)
        let entryCount = parsed.entries.reduce(0) { $0 + $1.domains.count }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(profile.isEnabled ? DS.brand : DS.textTertiary.opacity(0.4))
                    .frame(width: 8, height: 8)
                Text(profile.name.isEmpty ? "未命名分组" : profile.name)
                    .font(DS.font(13.5, .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                DSToggle(isOn: Binding(
                    get: { profile.isEnabled },
                    set: { enabled in
                        model.setHostsProfileEnabled(id: profile.id, enabled: enabled)
                    }
                ))
            }

            HStack(spacing: 6) {
                Text("\(entryCount) 条映射")
                    .font(DS.caption)
                    .foregroundStyle(DS.textSecondary)
                if !parsed.issues.isEmpty {
                    Text("\(parsed.issues.count) 处格式错误")
                        .font(DS.font(11, .medium))
                        .foregroundStyle(DS.danger)
                }
                Spacer()
                Button("仅用此组") {
                    model.activateOnlyHostsProfile(id: profile.id)
                }
                .buttonStyle(.dsGhost)
                .font(DS.font(11))
            }
        }
        .padding(10)
        .background(isSelected ? DS.selected : DS.card, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? DS.borderStrong : DS.border)
        }
        .contentShape(.rect(cornerRadius: 10))
        .onTapGesture {
            model.selectedHostsProfileID = profile.id
        }
    }

    // MARK: - 右侧编辑与预览

    private var rightWorkspacePane: some View {
        let conflicts = model.hostsConflicts
        let validationErrors = model.hostsValidationIssues

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                DSTabs(
                    selection: $rightTab,
                    options: RightTab.allCases.map { ($0, $0.rawValue) }
                )

                Spacer()

                if let profile = selectedProfile, rightTab == .editor {
                    Button {
                        deletingProfile = profile
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(DS.danger)
                    }
                    .buttonStyle(.dsGhost)
                    .help("删除当前分组")
                }

                Button {
                    Task { await model.applyHostsToSystem() }
                } label: {
                    if model.isApplyingHosts {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在写入…")
                        }
                    } else if model.hostsHasPendingChanges {
                        Label("应用到 /etc/hosts", systemImage: "checkmark.shield")
                    } else {
                        Label("已与系统同步", systemImage: "checkmark.circle")
                    }
                }
                .buttonStyle(.dsPrimary)
                .disabled(model.isApplyingHosts || !validationErrors.isEmpty || !model.hostsHasPendingChanges)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider().overlay(DS.border)

            VStack(alignment: .leading, spacing: 12) {
                if let err = model.hostsErrorMessage {
                    DSBanner(.danger, err)
                } else if let status = model.hostsStatusMessage {
                    DSBanner(.success, status)
                }

                if !validationErrors.isEmpty {
                    let preview = validationErrors.prefix(3).map(\.message).joined(separator: "；")
                    DSBanner(.danger, "已启用分组中存在格式错误，修复后才可应用：\(preview)")
                } else if !conflicts.isEmpty {
                    let summary = conflicts.prefix(2).map { conflict in
                        let targets = conflict.assignments.map { "\($0.profileName)(\($0.ip))" }.joined(separator: " vs ")
                        return "\(conflict.domain): \(targets)"
                    }.joined(separator: "；")
                    DSBanner(.warning, "多个启用分组存在域名冲突（系统通常以靠前条为准）：\(summary)")
                }

                switch rightTab {
                case .editor:
                    editorContent
                case .diff:
                    diffContent
                case .system:
                    systemHostsContent
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private var editorContent: some View {
        if let idx = selectedIndex {
            let profile = model.hostsProfiles[idx]
            let parsed = HostsFileProcessor.parseEntries(from: profile.content, profileID: profile.id, profileName: profile.name)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    TextField("分组名称，如「测试环境」「联调环境」", text: Binding(
                        get: { model.hostsProfiles.first(where: { $0.id == profile.id })?.name ?? "" },
                        set: { model.updateHostsProfile(id: profile.id, name: $0) }
                    ))
                    .textFieldStyle(.ds)
                    .frame(width: 260)

                    TextField("备注（可选）", text: Binding(
                        get: { model.hostsProfiles.first(where: { $0.id == profile.id })?.notes ?? "" },
                        set: { model.updateHostsProfile(id: profile.id, notes: $0) }
                    ))
                    .textFieldStyle(.ds)

                    DSToggle(isOn: Binding(
                        get: { model.hostsProfiles.first(where: { $0.id == profile.id })?.isEnabled ?? false },
                        set: { model.setHostsProfileEnabled(id: profile.id, enabled: $0) }
                    ))
                }

                if !parsed.issues.isEmpty {
                    DSBanner(.warning, parsed.issues.prefix(2).map(\.message).joined(separator: "；"))
                }

                DSCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Hosts 规则（每行格式：IP 域名1 域名2…，支持 # 注释）")
                                .font(DS.caption)
                                .foregroundStyle(DS.textSecondary)
                            Spacer()
                            Button("插入示例") {
                                let current = model.hostsProfiles.first(where: { $0.id == profile.id })?.content ?? ""
                                let sample = "\n# 示例 API 映射\n127.0.0.1 api.local.dev\n"
                                model.updateHostsProfile(id: profile.id, content: current + sample)
                            }
                            .buttonStyle(.dsGhost)
                        }

                        TextEditor(text: Binding(
                            get: { model.hostsProfiles.first(where: { $0.id == profile.id })?.content ?? "" },
                            set: { model.updateHostsProfile(id: profile.id, content: $0) }
                        ))
                        .font(DS.mono(13))
                        .lineSpacing(4)
                        .scrollContentBackground(.hidden)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(10)
                        .background(DS.well, in: .rect(cornerRadius: 8))
                    }
                }
            }
        } else {
            VStack(spacing: 10) {
                Spacer()
                Text("在左侧选择一个 Hosts 分组或点击右上角「新建分组」")
                    .font(DS.body)
                    .foregroundStyle(DS.textSecondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var diffContent: some View {
        let previewText = HostsFileProcessor.merge(
            systemContent: model.systemHostsContent,
            profiles: model.hostsProfiles
        )
        return VStack(alignment: .leading, spacing: 10) {
            Text("对比当前 `/etc/hosts` 与应用后结果（仅更新 `# >>> IronBowl Hosts Managed Start/End >>>` 托管区，不改动其他系统记录）：")
                .font(DS.caption)
                .foregroundStyle(DS.textSecondary)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(diffLines) { line in
                        HStack(spacing: 8) {
                            Text(line.kind == .removed ? "-" : (line.kind == .added ? "+" : " "))
                                .font(DS.mono(12))
                                .foregroundStyle(line.kind == .removed ? DS.danger : (line.kind == .added ? DS.success : DS.textTertiary))
                                .frame(width: 14)
                            Text(line.text)
                                .font(DS.mono(12))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            line.kind == .removed ? DS.danger.opacity(0.09)
                                : (line.kind == .added ? DS.success.opacity(0.09) : .clear),
                            in: .rect(cornerRadius: 4)
                        )
                    }
                }
                .padding(10)
            }
            .background(DS.well, in: .rect(cornerRadius: 10))
        }
        .task(id: previewText + "|" + model.systemHostsContent) {
            let left = model.systemHostsContent
            let right = previewText
            let computed = await DevConverters.computeLineDiffAsync(left: left, right: right, prettyJSON: false)
            guard !Task.isCancelled else { return }
            diffLines = computed
        }
    }

    private var systemHostsContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("系统 `/etc/hosts` 当前原始内容（只读）")
                    .font(DS.caption)
                    .foregroundStyle(DS.textSecondary)
                Spacer()
                Button("重新读取") {
                    model.reloadSystemHosts()
                }
                .buttonStyle(.dsSecondary)
                Button("复制全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.systemHostsContent, forType: .string)
                    model.hostsStatusMessage = "已复制系统 /etc/hosts 内容"
                }
                .buttonStyle(.dsSecondary)
            }

            ScrollView {
                Text(model.systemHostsContent.isEmpty ? "(空)" : model.systemHostsContent)
                    .font(DS.mono(12.5))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(DS.well, in: .rect(cornerRadius: 10))
        }
    }
}
