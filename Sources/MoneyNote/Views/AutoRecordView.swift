import SwiftUI
import AppIntents

// MARK: - 自动记账
/// 说明快捷指令用法 + 统一校验/回填链路下的站内"一句话记账"。
struct AutoRecordView: View {
    @Environment(Store.self) private var store

    @State private var quickNote = ""
    @State private var quickAmount = ""
    @State private var quickType: TxType = .expense
    @State private var feedback: QuickAddFeedback?
    @State private var isSubmitting = false
    @State private var inboxState: QuickAddInboxLoadState = .loaded([])
    @State private var inboxRefreshToken = 0

    private var canQuickAdd: Bool {
        EntryAmountParser.positiveCents(fromYuanText: quickAmount) != nil
    }

    private var loadedInboxRecords: [QuickAddInboxRecord] {
        guard case .loaded(let records) = inboxState else { return [] }
        return records
    }

    private var openInboxRecords: [QuickAddInboxRecord] {
        loadedInboxRecords
            .filter(\.isOpen)
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var recentInboxRecords: [QuickAddInboxRecord] {
        loadedInboxRecords
            .filter { $0.status != .pendingReview && $0.status != .processing && $0.status != .failed && $0.status != .conflict }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var inboxCorruption: (path: String, detail: String)? {
        guard case .corrupted(let path, let detail) = inboxState else { return nil }
        return (path, detail)
    }

    var body: some View {
        List {
            quickAddSection
            inboxSection
            recentInboxSection
            shortcutSection
        }
        .navigationTitle("自动记账")
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            reloadInbox()
        }
        .onAppear {
            reloadInbox()
        }
        .onChange(of: inboxRefreshToken) { _, _ in
            reloadInbox()
        }
    }

    // MARK: 站内一句话记账
    private var quickAddSection: some View {
        Section {
            Picker("类型", selection: $quickType) {
                Text("支出").tag(TxType.expense)
                Text("收入").tag(TxType.income)
            }
            .pickerStyle(.segmented)
            .disabled(isSubmitting)

            TextField("备注，如：午饭 美团", text: $quickNote)
                .textInputAutocapitalization(.never)
                .disabled(isSubmitting)

            HStack {
                Text("¥")
                    .foregroundStyle(Theme.accent)
                TextField("金额（元）", text: $quickAmount)
                    .keyboardType(.decimalPad)
                    .disabled(isSubmitting)
            }

            Button {
                quickAdd()
            } label: {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在校验并入账…")
                    } else {
                        Label("记一笔（校验后入账）", systemImage: "bolt.fill")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .disabled(!canQuickAdd || isSubmitting)
            .accessibilityLabel(isSubmitting ? "正在校验并入账" : "记一笔，校验后入账")

            if let feedback {
                feedbackView(feedback)
                if let recordID = feedback.recordID {
                    NavigationLink {
                        QuickAddInboxReviewView(recordID: recordID) {
                            inboxRefreshToken &+= 1
                        }
                    } label: {
                        Label("查看请求状态与核对", systemImage: "tray.full")
                    }
                }
            }
        } header: {
            Text("一句话记账")
        } footer: {
            Text("输入备注和金额，系统会结合已保存的账户、分类和商户偏好回填；校验通过后自动入账，无法唯一确定时会提示补全。")
        }
    }

    private func feedbackView(_ feedback: QuickAddFeedback) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(feedback.title, systemImage: feedback.systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(feedback.color)

            if let requestID = feedback.requestID {
                Text(
                    feedback.replayed
                        ? "命中此前入账记录 · 请求 \(QuickAddInboxPresentation.shortID(requestID))"
                        : "请求 \(QuickAddInboxPresentation.shortID(requestID))"
                )
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }

            ForEach(Array(feedback.messages.enumerated()), id: \.offset) { item in
                Text("• \(item.element)")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(Array(feedback.warnings.enumerated()), id: \.offset) { item in
                Text("提示：\(item.element)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: 收件箱
    private var inboxSection: some View {
        Section {
            NavigationLink {
                QuickAddInboxView()
            } label: {
                HStack {
                    Label("全部 QuickAdd 请求", systemImage: "tray.full")
                    Spacer()
                    if inboxCorruption != nil {
                        Text("读取失败")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.danger)
                    } else if openInboxRecords.isEmpty {
                        Text("无待处理")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(openInboxRecords.count) 条待处理")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.warning)
                    }
                }
            }

            if let inboxCorruption {
                Label("收件箱文件无法安全读取", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.danger)
                Text(inboxCorruption.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(inboxCorruption.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("原文件已保留；系统不会自动覆盖或修复它。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if openInboxRecords.isEmpty {
                Text("当前没有待核对、失败、冲突或处理中的请求。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(openInboxRecords.prefix(3))) { record in
                    NavigationLink {
                        QuickAddInboxReviewView(recordID: record.id) {
                            inboxRefreshToken &+= 1
                        }
                    } label: {
                        QuickAddInboxRow(record: record)
                    }
                }
                if openInboxRecords.count > 3 {
                    Text("另有 \(openInboxRecords.count - 3) 条待处理请求，请进入收件箱查看。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("QuickAdd 收件箱")
        } footer: {
            Text("App Intent / Siri 与站内一句话记账共用同一收件箱；失败、冲突、重试和待核对原因都会保留。")
        }
    }

    @ViewBuilder
    private var recentInboxSection: some View {
        if inboxCorruption == nil && !recentInboxRecords.isEmpty {
            Section {
                ForEach(Array(recentInboxRecords.prefix(2))) { record in
                    NavigationLink {
                        QuickAddInboxReviewView(recordID: record.id) {
                            inboxRefreshToken &+= 1
                        }
                    } label: {
                        QuickAddInboxRow(record: record)
                    }
                }
                if recentInboxRecords.count > 2 {
                    Text("另有 \(recentInboxRecords.count - 2) 条历史记录，请进入收件箱查看。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("最近入账与追踪")
            } footer: {
                Text("已入账请求可查看对应交易或撤销；重放项会标明命中此前记录。")
            }
        }
    }

    // MARK: 快捷指令入口
    private var shortcutSection: some View {
        Section {
            if #available(iOS 16.0, *) {
                ShortcutsLink()
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("对 Siri 说", systemImage: "mic.fill")
                    .font(.subheadline.weight(.semibold))
                Text("「用 MoneyNote 记一笔」")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("也可在「快捷指令」App 中添加到桌面或自动化，实现真正的自动记账（如收到支付短信后触发、每天定时提醒记账）。")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
        } header: {
            Text("快捷指令 / Siri")
        }
    }

    // MARK: - 逻辑
    private func quickAdd() {
        guard !isSubmitting,
              EntryAmountParser.positiveCents(fromYuanText: quickAmount) != nil else { return }
        let note = quickNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let amountText = quickAmount.trimmingCharacters(in: .whitespacesAndNewlines)
        let type = quickType
        let store = self.store
        isSubmitting = true
        feedback = nil
        Task { @MainActor in
            do {
                let outcome = try await QuickAddInboxProcessor(
                    ledger: store,
                    inbox: .shared
                ).submitNew(
                    note: note,
                    amountText: amountText,
                    type: type,
                    origin: .inApp
                )
                feedback = makeFeedback(from: outcome)
                quickNote = ""
                quickAmount = ""
                reloadInbox()
            } catch {
                feedback = QuickAddFeedback(
                    kind: .rejected,
                    title: "保存到收件箱失败",
                    messages: [error.localizedDescription],
                    warnings: [],
                    recordID: nil,
                    requestID: nil,
                    replayed: false
                )
            }
            isSubmitting = false
        }
    }

    private func makeFeedback(from outcome: QuickAddInboxRunResult) -> QuickAddFeedback {
        let record = outcome.record
        switch outcome {
        case .completed(let record, let replayed):
            let receipt = record.receipt
            let transaction = receipt.flatMap { receipt in
                store.transactions.first(where: { $0.id == receipt.transactionId })
                    ?? receipt.transaction
            }
            let categoryName = transaction.flatMap { store.category($0.categoryId)?.name } ?? "未分类"
            let cents = receipt?.entry.amountCents
                ?? record.explicitInput.amountCents
                ?? EntryAmountParser.positiveCents(fromYuanText: record.request.amountText)
                ?? 0
            let note = record.request.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = "\(note.isEmpty ? "无备注" : note) · ¥\(Money.display(cents)) · \(categoryName)"
            return QuickAddFeedback(
                kind: .posted,
                title: replayed ? "命中此前入账记录" : "本次已入账",
                messages: [summary],
                warnings: record.warnings,
                recordID: record.id,
                requestID: record.id,
                replayed: replayed
            )
        case .pendingReview(let record):
            return QuickAddFeedback(
                kind: .needsReview,
                title: "已保存，等待核对",
                messages: record.reasons.isEmpty ? ["请补全账户、分类或核对重复。"] : record.reasons,
                warnings: record.warnings,
                recordID: record.id,
                requestID: record.id,
                replayed: false
            )
        case .failed(let record):
            var messages = record.reasons
            if let lastError = record.lastError, !messages.contains(lastError) {
                messages.append(lastError)
            }
            var remainingWarnings = record.warnings
            if messages.isEmpty {
                if let firstWarning = remainingWarnings.first {
                    messages = [firstWarning]
                    remainingWarnings.removeFirst()
                } else {
                    messages = ["校验失败，请修改后重试。"]
                }
            }
            return QuickAddFeedback(
                kind: .rejected,
                title: "未入账，已保存",
                messages: messages,
                warnings: remainingWarnings,
                recordID: record.id,
                requestID: record.id,
                replayed: false
            )
        case .conflict(let record):
            var messages = record.reasons
            if let lastError = record.lastError, !messages.contains(lastError) {
                messages.append(lastError)
            }
            return QuickAddFeedback(
                kind: .needsReview,
                title: "提交冲突，已保留",
                messages: messages.isEmpty ? ["请核对原请求与账本状态后重试。"] : messages,
                warnings: record.warnings,
                recordID: record.id,
                requestID: record.id,
                replayed: false
            )
        case .busy:
            return QuickAddFeedback(
                kind: .needsReview,
                title: "请求正在处理",
                messages: ["另一个操作正在处理这笔请求，请稍后查看结果。"],
                warnings: [],
                recordID: record.id,
                requestID: record.id,
                replayed: false
            )
        case .stale:
            return QuickAddFeedback(
                kind: .needsReview,
                title: "请求状态已变化",
                messages: ["原记录已保留，请核对最新状态后再操作。"],
                warnings: [],
                recordID: record.id,
                requestID: record.id,
                replayed: false
            )
        case .superseded:
            return QuickAddFeedback(
                kind: .needsReview,
                title: "请求已另存",
                messages: ["这条请求已归档，请查看新请求的核对结果。"],
                warnings: [],
                recordID: record.id,
                requestID: record.id,
                replayed: false
            )
        }
    }

    private func reloadInbox() {
        inboxState = QuickAddInboxStore.shared.loadState()
    }
}

private struct QuickAddFeedback: Identifiable {
    enum Kind {
        case posted
        case needsReview
        case rejected
    }

    let id = UUID()
    let kind: Kind
    let title: String
    let messages: [String]
    let warnings: [String]
    let recordID: String?
    let requestID: String?
    let replayed: Bool

    var color: Color {
        switch kind {
        case .posted: return Theme.income
        case .needsReview: return Theme.warning
        case .rejected: return Theme.danger
        }
    }

    var systemImage: String {
        switch kind {
        case .posted: return "checkmark.circle.fill"
        case .needsReview: return "exclamationmark.triangle.fill"
        case .rejected: return "xmark.octagon.fill"
        }
    }
}
