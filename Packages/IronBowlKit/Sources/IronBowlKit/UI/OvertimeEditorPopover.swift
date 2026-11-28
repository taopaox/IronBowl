import SwiftUI

/// 共享的自定义加班设置面板：支持快捷预设、±0.5h 步进、直接输入任意时长、休息日午休开关以及钉钉打卡/预计下班实时预览。
public struct DSOvertimeEditorView: View {
    public let workCalendar: WorkCalendar
    public let date: Date
    public var compact: Bool = false
    public var onClose: (() -> Void)?

    @State private var inputText = ""
    @State private var inputError: String?
    @FocusState private var inputFocused: Bool

    public init(
        workCalendar: WorkCalendar,
        date: Date,
        compact: Bool = false,
        onClose: (() -> Void)? = nil
    ) {
        self.workCalendar = workCalendar
        self.date = date
        self.compact = compact
        self.onClose = onClose
    }

    private var isToday: Bool {
        Calendar.current.isDateInToday(date)
    }

    private var dayInfo: DayInfo {
        workCalendar.dayInfo(date)
    }

    private var isWorkday: Bool {
        dayInfo.isWorkday
    }

    private var presets: [Double] {
        isWorkday ? [1, 2, 3, 4] : [2, 4, 6, 8]
    }

    private var currentOvertime: Double {
        workCalendar.overtimeHours(on: date)
    }

    private var titleText: String {
        if !isWorkday {
            return isToday ? "休息日加班设置" : "\(dayInfo.name ?? "休息日")加班设置"
        }
        return isToday ? "今日加班设置" : "加班时长设置"
    }

    public var body: some View {
        let ot = currentOvertime
        let padding: CGFloat = compact ? 12 : 16

        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            header(overtime: ot)

            presetRow(overtime: ot)

            customInputSection(overtime: ot)

            if !isWorkday && workCalendar.lunchMinutes > 0 {
                offDayLunchRow
            }

            schedulePreviewCard(overtime: ot)

            if !compact || onClose != nil {
                footerBar(overtime: ot)
            }
        }
        .padding(padding)
        .frame(width: compact ? nil : DS.s(316))
        .background(compact ? DS.well.opacity(0.45) : DS.canvas)
        .onAppear {
            syncInputText(from: currentOvertime)
        }
        .onChange(of: currentOvertime) { _, newValue in
            syncInputText(from: newValue)
            inputError = nil
        }
    }

    private func header(overtime: Double) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.badge.plus")
                .font(DS.font(13, .semibold))
                .foregroundStyle(.purple)

            Text(titleText)
                .font(DS.font(compact ? 13 : 14, .semibold))
                .foregroundStyle(DS.text)

            Spacer(minLength: 4)

            if overtime > 0 {
                Tag("加班 +\(WorkCalendar.hoursText(overtime))h", color: .purple)
            } else {
                Text("未设置")
                    .font(DS.font(11.5))
                    .foregroundStyle(DS.textTertiary)
            }
        }
    }

    private func presetRow(overtime: Double) -> some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.self) { hours in
                let active = abs(overtime - hours) < 0.01
                let label = WorkCalendar.hoursText(hours)
                Button {
                    workCalendar.toggleOvertimeHours(hours, on: date)
                } label: {
                    Text("+\(label)h")
                        .font(DS.font(12, active ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(active ? Color.purple : DS.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: DS.s(26))
                        .background(active ? Color.purple.opacity(0.14) : DS.card, in: .capsule)
                        .overlay {
                            Capsule().strokeBorder(active ? Color.purple.opacity(0.5) : DS.borderStrong)
                        }
                }
                .buttonStyle(.plain)
                .help(active ? "点击取消加班" : "设为加班 \(label) 小时")
            }
        }
    }

    private func customInputSection(overtime: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    stepperButton(
                        systemImage: "minus",
                        label: "减少 0.5 小时",
                        disabled: overtime <= 0
                    ) {
                        workCalendar.adjustOvertimeHours(by: -WorkCalendar.overtimeStepHours, on: date)
                    }

                    Rectangle()
                        .fill(DS.border)
                        .frame(width: 1, height: DS.s(14))

                    stepperButton(
                        systemImage: "plus",
                        label: "增加 0.5 小时",
                        disabled: overtime >= WorkCalendar.maxOvertimeHours
                    ) {
                        workCalendar.adjustOvertimeHours(by: WorkCalendar.overtimeStepHours, on: date)
                    }
                }
                .background(DS.card, in: .rect(cornerRadius: DS.controlRadius))
                .overlay { RoundedRectangle(cornerRadius: DS.controlRadius).strokeBorder(DS.borderStrong) }

                HStack(spacing: 4) {
                    TextField("例如 5.5", text: $inputText)
                        .textFieldStyle(.plain)
                        .font(DS.font(13).monospacedDigit())
                        .focused($inputFocused)
                        .onSubmit { applyCustomInput() }
                    Text("小时")
                        .font(DS.font(11.5))
                        .foregroundStyle(DS.textTertiary)
                }
                .padding(.horizontal, 9)
                .frame(height: DS.s(28))
                .background(DS.card, in: .rect(cornerRadius: DS.controlRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: DS.controlRadius)
                        .strokeBorder(inputFocused ? Color.purple.opacity(0.65) : DS.borderStrong)
                }

                Button("应用") {
                    applyCustomInput()
                }
                .buttonStyle(.dsSecondary)
                .controlSize(.small)
            }

            if let inputError {
                Text(inputError)
                    .font(DS.font(11))
                    .foregroundStyle(DS.danger)
            } else {
                Text("支持 0.5～12 小时（按 0.5h 步进），输入 0 可清除")
                    .font(DS.font(11))
                    .foregroundStyle(DS.textTertiary)
            }
        }
    }

    private var offDayLunchRow: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("超过 4 小时计入午休（\(workCalendar.lunchMinutes) 分钟）")
                    .font(DS.font(12, .medium))
                    .foregroundStyle(DS.text)
                Text("上午开始加班超 4 小时时，下班时间自动顺延午休。")
                    .font(DS.font(10.5))
                    .foregroundStyle(DS.textTertiary)
            }
            Spacer(minLength: 4)
            DSToggle(isOn: Binding(
                get: { workCalendar.offDayOvertimeIncludeLunch },
                set: { workCalendar.setOffDayOvertimeIncludeLunch($0) }
            ))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(DS.card, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(DS.border) }
    }

    private func schedulePreviewCard(overtime: Double) -> some View {
        let clockIn = workCalendar.clockIn(on: date)
        let offText = workCalendar.offWorkTimeText(on: date)
        let appliedLunch = workCalendar.offDayOvertimeLunchMinutes(on: date)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if let clockIn {
                    Image(systemName: "checkmark.circle.fill")
                        .font(DS.font(11.5))
                        .foregroundStyle(DS.success)
                    Text("上班打卡：\(WorkCalendar.hmText(clockIn))（钉钉）")
                        .font(DS.font(12).monospacedDigit())
                        .foregroundStyle(DS.text)
                } else {
                    Image(systemName: "sunrise")
                        .font(DS.font(11.5))
                        .foregroundStyle(DS.textSecondary)
                    Text(isToday && workCalendar.isDingTalkEnabled
                        ? "上班起点：\(workCalendar.onWorkTimeText(on: date))（未读取到打卡）"
                        : "上班起点：\(workCalendar.onWorkTimeText(on: date))")
                        .font(DS.font(12).monospacedDigit())
                        .foregroundStyle(DS.textSecondary)
                }

                Spacer(minLength: 4)

                if isToday && workCalendar.isDingTalkEnabled {
                    Button {
                        Task { await workCalendar.syncAttendance(for: date) }
                    } label: {
                        if workCalendar.isSyncingAttendance {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("同步打卡")
                                .font(DS.font(11, .medium))
                        }
                    }
                    .buttonStyle(.dsSecondary)
                    .controlSize(.mini)
                    .disabled(workCalendar.isSyncingAttendance)
                }
            }

            if overtime > 0, let offText {
                HStack(spacing: 6) {
                    Image(systemName: "sunset")
                        .font(DS.font(11.5))
                        .foregroundStyle(.purple)
                    Text("预计下班：\(offText)\(appliedLunch > 0 ? "（含午休 \(appliedLunch) 分钟）" : "")")
                        .font(DS.font(12, .semibold).monospacedDigit())
                        .foregroundStyle(.purple)
                }

                if isToday {
                    Text("下班前将按「定时任务」触发下班打卡提醒")
                        .font(DS.font(11))
                        .foregroundStyle(DS.textTertiary)
                }
            } else if !isWorkday {
                Text("设置加班时长后将自动开启下班倒计时与下班打卡提醒")
                    .font(DS.font(11))
                    .foregroundStyle(DS.textTertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(compact ? DS.card : DS.well, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(DS.border) }
    }

    private func footerBar(overtime: Double) -> some View {
        HStack {
            if overtime > 0 {
                Button("清除加班") {
                    workCalendar.setOvertimeHours(0, on: date)
                    inputError = nil
                }
                .buttonStyle(.dsSecondary)
                .controlSize(.small)
            }
            Spacer()
            if let onClose {
                Button("完成") {
                    applyCustomInputIfChanged()
                    onClose()
                }
                .buttonStyle(.dsPrimary)
                .controlSize(.small)
            }
        }
    }

    private func stepperButton(
        systemImage: String,
        label: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(DS.font(11, .semibold))
                .foregroundStyle(disabled ? DS.textTertiary : DS.text)
                .frame(width: DS.s(26), height: DS.s(28))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private func syncInputText(from hours: Double) {
        inputText = hours > 0 ? WorkCalendar.hoursText(hours) : ""
    }

    private func applyCustomInput() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            workCalendar.setOvertimeHours(0, on: date)
            inputError = nil
            return
        }
        guard let parsed = Self.parseCustomHours(trimmed) else {
            inputError = "请输入 0～\(Int(WorkCalendar.maxOvertimeHours)) 之间的有效小时数"
            return
        }
        inputError = nil
        workCalendar.setOvertimeHours(parsed, on: date)
        syncInputText(from: workCalendar.overtimeHours(on: date))
    }

    private func applyCustomInputIfChanged() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Self.parseCustomHours(trimmed) else { return }
        if abs(parsed - currentOvertime) > 0.001 {
            workCalendar.setOvertimeHours(parsed, on: date)
        }
    }

    /// 解析用户输入的加班时长文本（支持 `"6"`、`"4.5"`、`"3.5h"`、`"5小时"`、`"0"`），失败或越界返回 `nil`。
    public nonisolated static func parseCustomHours(_ text: String) -> Double? {
        var normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        for suffix in ["小时", "hrs", "hr", "h"] where normalized.hasSuffix(suffix) {
            normalized.removeLast(suffix.count)
            break
        }
        normalized = normalized
            .replacingOccurrences(of: "。", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, let value = Double(normalized), value.isFinite, value >= 0 else {
            return nil
        }
        let rounded = (value * 2).rounded() / 2
        return min(WorkCalendar.maxOvertimeHours, max(0, rounded))
    }
}
