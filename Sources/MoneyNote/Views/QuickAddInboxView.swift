import SwiftUI

extension QuickAddInboxOrigin {
    var displayName: String {
        switch self {
        case .appIntent: return "Siri / 快捷指令"
        case .inApp: return "站内 QuickAdd"
        }
    }
}

extension QuickAddInboxStatus {
    var displayName: String {
        switch self {
        case .pendingReview: return "等待核对"
        case .processing: return "处理中"
        case .committed: return "已入账"
        case .failed: return "未入账"
        case .conflict: return "提交冲突"
        case .undone: return "已撤销"
        case .superseded: return "已另存"
        }
    }

    var systemImage: String {
        switch self {
        case .pendingReview: return "exclamationmark.triangle.fill"
        case .processing: return "hourglass.circle.fill"
        case .committed: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .conflict: return "arrow.triangle.branch"
        case .undone: return "arrow.uturn.backward.circle.fill"
        case .superseded: return "doc.on.doc.fill"
        }
    }

    var tint: Color {
        switch self {
        case .pendingReview, .processing, .conflict:
            return Theme.warning
        case .committed:
            return Theme.income
        case .failed:
            return Theme.danger
        case .undone, .superseded:
            return .secondary
        }
    }
}

enum QuickAddInboxPresentation {
    static func amountText(for record: QuickAddInboxRecord) -> String {
        if let cents = record.receipt?.entry.amountCents
            ?? record.explicitInput.amountCents
            ?? EntryAmountParser.positiveCents(fromYuanText: record.request.amountText) {
            return "¥\(Money.display(cents))"
        }
        let raw = record.request.amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "金额未填写" : "\(raw) 元"
    }

    static func noteText(for record: QuickAddInboxRecord) -> String {
        let cleaned = record.request.note.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "无备注" : cleaned
    }

    static func detailText(for record: QuickAddInboxRecord) -> String? {
        switch record.status {
        case .pendingReview, .failed, .conflict:
            return record.lastError ?? record.reasons.first
        case .processing:
            return "正在校验并提交，请稍候刷新。"
        case .committed:
            return record.postingWasReplay
                ? "命中此前入账记录，未重复写入账本。"
                : "本次新入账，可在详情中查看或撤销。"
        case .undone:
            return "此请求已撤销，不会再次自动恢复入账。"
        case .superseded:
            if let replacement = record.supersededBy {
                return "已另存为请求 \(shortID(replacement))。"
            }
            return nil
        }
    }

    static func timestampText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    static func fullTimestampText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    static func shortID(_ id: String) -> String {
        guard id.count > 18 else { return id }
        return "\(id.prefix(12))…\(id.suffix(6))"
    }
}

struct QuickAddInboxRow: View {
    let record: QuickAddInboxRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(record.status.displayName, systemImage: record.status.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(record.status.tint)
                Spacer()
                Text(record.request.type.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(QuickAddInboxPresentation.noteText(for: record))
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                Spacer()
                Text(QuickAddInboxPresentation.amountText(for: record))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.amountColor(for: record.request.type))
            }

            if let detail = QuickAddInboxPresentation.detailText(for: record) {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(record.status == .failed ? Theme.danger : .secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                Text(record.request.origin.displayName)
                Text("·")
                Text(QuickAddInboxPresentation.timestampText(record.updatedAt))
                if record.attempts > 0 {
                    Text("·")
                    Text("尝试 \(record.attempts) 次")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct QuickAddInboxView: View {
    @State private var loadState: QuickAddInboxLoadState = .loaded([])
    @State private var refreshToken = 0

    private var openRecords: [QuickAddInboxRecord] {
        guard case .loaded(let records) = loadState else { return [] }
        return records
            .filter(\.isOpen)
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var finishedRecords: [QuickAddInboxRecord] {
        guard case .loaded(let records) = loadState else { return [] }
        return records
            .filter { $0.status == .committed || $0.status == .undone }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var supersededRecords: [QuickAddInboxRecord] {
        guard case .loaded(let records) = loadState else { return [] }
        return records
            .filter { $0.status == .superseded }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var corruption: (path: String, detail: String)? {
        guard case .corrupted(let path, let detail) = loadState else { return nil }
        return (path, detail)
    }

    var body: some View {
        List {
            if let corruption {
                Section {
                    Label("收件箱文件无法安全读取", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(Theme.danger)
                    Text(corruption.detail)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(corruption.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button("重新读取") {
                        reload()
                    }
                } footer: {
                    Text("原文件已保留；系统不会自动覆盖或修复损坏的收件箱。")
                }
            } else if openRecords.isEmpty && finishedRecords.isEmpty && supersededRecords.isEmpty {
                Section {
                    ContentUnavailableView(
                        "收件箱为空",
                        systemImage: "tray",
                        description: Text("站内一句话记账以及 Siri / 快捷指令提交的请求会保存在这里。")
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                openSection
                finishedSection
                supersededSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("QuickAdd 收件箱")
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            reload()
        }
        .onAppear {
            reload()
        }
        .onChange(of: refreshToken) { _, _ in
            reload()
        }
    }

    @ViewBuilder
    private var openSection: some View {
        Section {
            if openRecords.isEmpty {
                Text("没有待核对或处理中的请求。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(openRecords) { record in
                    NavigationLink {
                        QuickAddInboxReviewView(recordID: record.id) {
                            refreshToken &+= 1
                        }
                    } label: {
                        QuickAddInboxRow(record: record)
                    }
                }
            }
        } header: {
            Text("待处理 · \(openRecords.count)")
        } footer: {
            Text("待核对、失败、冲突和处理中的请求会保留在此处；补全字段后可重新提交。")
        }
    }

    @ViewBuilder
    private var finishedSection: some View {
        if !finishedRecords.isEmpty {
            Section {
                ForEach(finishedRecords) { record in
                    NavigationLink {
                        QuickAddInboxReviewView(recordID: record.id) {
                            refreshToken &+= 1
                        }
                    } label: {
                        QuickAddInboxRow(record: record)
                    }
                }
            } header: {
                Text("已入账与撤销")
            } footer: {
                Text("已入账请求可进入详情查看对应交易或撤销自动入账；命中此前记录时会明确标记重放。")
            }
        }
    }

    @ViewBuilder
    private var supersededSection: some View {
        if !supersededRecords.isEmpty {
            Section("已另存归档") {
                ForEach(Array(supersededRecords.prefix(20))) { record in
                    NavigationLink {
                        QuickAddInboxReviewView(recordID: record.id) {
                            refreshToken &+= 1
                        }
                    } label: {
                        QuickAddInboxRow(record: record)
                    }
                }
                if supersededRecords.count > 20 {
                    Text("另有 \(supersededRecords.count - 20) 条更早的归档记录")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func reload() {
        loadState = QuickAddInboxStore.shared.loadState()
    }
}
