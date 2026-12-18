import SwiftUI

/// 普通 CRUD 的持久化失败反馈；只有真正写入磁盘后才允许用户认为数据安全。
struct PersistenceStatusBanner: View {
    @Environment(Store.self) private var store
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var isRetrying = false
    @State private var showRepairConfirmation = false
    @State private var repairFeedback: RepairFeedback?

    private enum RepairFeedback: Equatable {
        case repaired(backupName: String?)
        case failed(String)

        var message: String {
            switch self {
            case .repaired(let backupName):
                guard let backupName, !backupName.isEmpty else {
                    return "已用当前内存中的账本重建可写存档。"
                }
                return "损坏存档已备份为「\(backupName)」，并已用当前账本重建可写存档。"
            case .failed(let message):
                return message
            }
        }
    }

    var body: some View {
        Group {
            if let issue = store.persistenceIssue {
                issueBanner(issue)
            } else if let repairFeedback {
                feedbackBanner(repairFeedback)
            }
        }
        .alert("备份并重置存档？", isPresented: $showRepairConfirmation) {
            Button("取消", role: .cancel) {}
            Button("备份并重置", role: .destructive) {
                repairCorruptArchive()
            }
        } message: {
            Text("损坏的原存档会先另存为备份，再使用当前内存中的账本重置可写存档。此操作不可撤销，也不会恢复损坏文件中的旧数据。")
        }
        .onChange(of: store.persistenceIssue) { oldValue, newValue in
            if oldValue == nil, newValue != nil, isRepairSuccess {
                repairFeedback = nil
            }
        }
    }

    private func issueBanner(_ issue: StorePersistenceIssue) -> some View {
        let symbol: String
        let color: Color
        switch issue {
        case .crossProcessConflict:
            symbol = "arrow.triangle.2.circlepath.circle.fill"
            color = Theme.warning
        case .corruptArchive:
            symbol = "archivebox.fill"
            color = Theme.danger
        case .encodingFailed, .ioFailed:
            symbol = "exclamationmark.triangle.fill"
            color = Theme.warning
        }

        return VStack(spacing: 0) {
            bannerRow {
                messageLabel(issue.message, symbol: symbol, color: color)
            } trailing: {
                actionButton(for: issue)
            }
            if let repairFailureMessage {
                Divider()
                    .padding(.horizontal, Theme.Spacing.m)
                Label(repairFailureMessage, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, Theme.Spacing.xs)
            }
        }
        .persistenceBannerChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("账本保存提醒：\(issue.message)")
    }

    private func feedbackBanner(_ feedback: RepairFeedback) -> some View {
        let isSuccess: Bool
        let symbol: String
        let color: Color
        switch feedback {
        case .repaired:
            isSuccess = true
            symbol = "checkmark.circle.fill"
            color = Theme.income
        case .failed:
            isSuccess = false
            symbol = "xmark.octagon.fill"
            color = Theme.danger
        }

        return bannerRow {
            messageLabel(feedback.message, symbol: symbol, color: color)
        } trailing: {
            Button("知道了") {
                repairFeedback = nil
            }
            .accessibilityLabel(isSuccess ? "关闭存档修复完成提示" : "关闭存档修复失败提示")
        }
        .persistenceBannerChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("账本保存提醒：\(feedback.message)")
    }

    @ViewBuilder
    private func actionButton(for issue: StorePersistenceIssue) -> some View {
        Group {
            switch issue {
            case .crossProcessConflict:
                Button("重新载入") {
                    reloadFromDisk()
                }
                .accessibilityLabel("重新载入磁盘上的最新账本")
            case .corruptArchive:
                Button("备份并重置") {
                    showRepairConfirmation = true
                }
                .tint(Theme.danger)
                .accessibilityLabel("备份损坏存档并重置")
            case .encodingFailed, .ioFailed:
                Button(isRetrying ? "保存中…" : "重试") {
                    retrySave()
                }
                .disabled(isRetrying)
                .accessibilityLabel(isRetrying ? "正在重试保存" : "重试保存")
            }
        }
        .font(.footnote.weight(.semibold))
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(minHeight: 44)
    }

    @ViewBuilder
    private func bannerRow<Leading: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                leading()
                HStack {
                    Spacer(minLength: 0)
                    trailing()
                }
            }
        } else {
            HStack(alignment: .center, spacing: Theme.Spacing.s) {
                leading()
                Spacer(minLength: Theme.Spacing.s)
                trailing()
            }
        }
    }

    private func messageLabel(
        _ message: String,
        symbol: String,
        color: Color
    ) -> some View {
        HStack(alignment: .center, spacing: Theme.Spacing.s) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var repairFailureMessage: String? {
        guard let repairFeedback else { return nil }
        if case .failed(let message) = repairFeedback {
            return message
        }
        return nil
    }

    private var isRepairSuccess: Bool {
        guard let repairFeedback else { return false }
        if case .repaired = repairFeedback {
            return true
        }
        return false
    }

    private func retrySave() {
        repairFeedback = nil
        isRetrying = true
        Task { @MainActor in
            let saved = await store.flush()
            isRetrying = false
            if saved {
                repairFeedback = nil
            }
        }
    }

    private func reloadFromDisk() {
        repairFeedback = nil
        _ = store.recoverFromExternalConflict()
    }

    private func repairCorruptArchive() {
        guard let issue = store.persistenceIssue,
              case .corruptArchive = issue else {
            repairFeedback = nil
            return
        }
        let previousBackupName = store.recoveryBackupName
        repairFeedback = nil
        if store.repairCorruptArchive() {
            let backupName = store.recoveryBackupName != previousBackupName
                ? store.recoveryBackupName
                : nil
            repairFeedback = .repaired(backupName: backupName)
        } else if store.persistenceIssue != nil {
            repairFeedback = .failed("备份并重置未完成，请先处理上方提示后再试。")
        } else {
            repairFeedback = .failed("备份并重置未完成，损坏存档未被修改。")
        }
    }
}

private extension View {
    func persistenceBannerChrome() -> some View {
        padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.xs)
            .background(Color(.secondarySystemGroupedBackground))
            .overlay(alignment: .bottom) {
                Divider()
            }
    }
}

extension View {
    /// 将持久化状态固定在当前视口顶部安全区，不随页面滚动或被根视图遮挡。
    func persistenceStatusBanner() -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            PersistenceStatusBanner()
        }
    }
}
