import SwiftUI

// MARK: - 离线模型管理页
//
// 保留原生 List 分组，负责模型能力说明、下载、启用与删除。
// 下载和内存门槛与端侧引擎使用同一份模型描述和设备判断。
struct LocalModelView: View {
    @Environment(Store.self) private var store
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var manager = ModelDownloadManager.shared
    @State private var pendingDelete: ModelDescriptor?
    @State private var pendingTextModel: ModelDescriptor?
    @State private var deletingModels: Set<String> = []
    @State private var deleteFailure: DeletionFailure?

    private struct DeletionFailure: Identifiable {
        let id = UUID()
        let modelName: String
        let message: String
    }

    private var visionModels: [ModelDescriptor] {
        ModelCatalog.builtin.filter { $0.isVision && !$0.isCandidate }
    }

    private var textModels: [ModelDescriptor] {
        ModelCatalog.builtin.filter { !$0.isVision && !$0.isCandidate }
    }

    private var candidateModels: [ModelDescriptor] {
        ModelCatalog.builtin.filter(\.isCandidate)
    }

    private var deleteConfirmationPresented: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { isPresented in
                if !isPresented { pendingDelete = nil }
            }
        )
    }

    private var textSelectionPresented: Binding<Bool> {
        Binding(
            get: { pendingTextModel != nil },
            set: { isPresented in
                if !isPresented { pendingTextModel = nil }
            }
        )
    }

    private var deleteFailurePresented: Binding<Bool> {
        Binding(
            get: { deleteFailure != nil },
            set: { isPresented in
                if !isPresented { deleteFailure = nil }
            }
        )
    }

    var body: some View {
        List {
            statusSection

            Section {
                ForEach(visionModels) { model in
                    deletableModelRow(model)
                }
            } header: {
                Text("视觉模型")
            } footer: {
                Text("支持截图识图和文字记账，按推荐优先级排列。首次使用建议先下载 VisionPsy2-850M；下载后点「使用」启用。模型未就绪时，请在上一页改选其他本地引擎。")
            }

            if !textModels.isEmpty {
                Section {
                    ForEach(textModels) { model in
                        deletableModelRow(model)
                    }
                } header: {
                    Text("文字模型")
                } footer: {
                    Text("仅支持文字助手和工具调用，不能识别截图。选用后会替换当前离线模型；需要截图记账时，请重新启用视觉模型。")
                }
            }

            if !candidateModels.isEmpty {
                Section {
                    ForEach(candidateModels) { model in
                        deletableModelRow(model)
                    }
                } header: {
                    Text("候选模型")
                } footer: {
                    Text("尚未完成正式验收，可先下载试用。同一时间只下载一个模型，内存中也只加载一个模型。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("离线模型")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { manager.refreshAll() }
        .confirmationDialog(
            "删除模型文件？",
            isPresented: deleteConfirmationPresented,
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { model in
            Button("删除", role: .destructive) {
                deleteModel(model)
            }
            Button("取消", role: .cancel) {
                pendingDelete = nil
            }
        } message: { model in
            Text("将删除「\(model.displayName)」的已下载或未完成文件。如果正在使用，还会清除当前模型并把本地引擎切回「自动(推荐)」。此操作不可撤销。")
        }
        .alert(
            "文字模型不支持截图识别",
            isPresented: textSelectionPresented,
            presenting: pendingTextModel
        ) { model in
            Button("仍要选用") {
                select(model)
                pendingTextModel = nil
            }
            Button("取消", role: .cancel) {
                pendingTextModel = nil
            }
        } message: { model in
            Text("选用「\(model.displayName)」后，截图记账将不可用，直到重新启用视觉模型。")
        }
        .alert(
            "无法删除模型",
            isPresented: deleteFailurePresented,
            presenting: deleteFailure
        ) { _ in
            Button("好", role: .cancel) {
                deleteFailure = nil
            }
        } message: { failure in
            Text("「\(failure.modelName)」的文件未能删除：\(failure.message)")
        }
    }

    private var statusSection: some View {
        Section {
            LabeledContent("当前模型", value: selectedModelSummary)
            LabeledContent("本机内存", value: Self.memoryText(ModelCatalog.deviceMemoryBytes))
            LabeledContent("模型占用", value: ModelDownloadManager.humanBytes(
                ModelCatalog.builtin.reduce(0) { $0 + manager.diskUsage($1) }
            ))
        } header: {
            Text("本机状态")
        } footer: {
            Text("模型文件可保存在本机，运行时同一时间只加载一个模型；切换不会删除已下载文件。向左轻扫或长按模型可删除本地文件。")
        }
    }

    private var selectedModelSummary: String {
        guard let selected = ModelCatalog.model(store.settings.ai.selectedModelId) else {
            let readyCount = ModelCatalog.builtin.filter { manager.isReady($0) }.count
            return readyCount == 0 ? "未选择" : "未选择（已下载 \(readyCount) 个）"
        }
        let name = selected.isCandidate ? "\(selected.displayName) · 候选" : selected.displayName
        guard manager.isReady(selected) else { return "\(name) · 未就绪" }
        guard ModelCatalog.isCompatibleWithThisDevice(selected) else {
            return "\(name) · 内存不足"
        }
        let displayName = selected.isVision ? name : "\(name) · 仅文字"
        if store.settings.ai.mode == .auto {
            switch store.settings.ai.localEngine {
            case .miniCPMV, .auto:
                return "\(displayName) · 本地备选"
            case .foundationModels, .rule:
                return "\(displayName) · 未启用"
            }
        }
        guard store.settings.ai.mode == .local else {
            return "\(displayName) · 未启用"
        }
        switch store.settings.ai.localEngine {
        case .miniCPMV:
            return displayName
        case .auto:
            return "\(displayName) · 自动首选"
        case .foundationModels, .rule:
            return "\(displayName) · 未启用"
        }
    }

    private func isModelActive(_ model: ModelDescriptor) -> Bool {
        store.settings.ai.selectedModelId == model.id
            && store.settings.ai.localEngine == .miniCPMV
            && (store.settings.ai.mode == .local || store.settings.ai.mode == .auto)
    }

    private func isModelSelected(_ model: ModelDescriptor) -> Bool {
        store.settings.ai.selectedModelId == model.id
    }

    private func downloadState(for model: ModelDescriptor) -> ModelDownloadManager.DownloadStatus {
        manager.status[model.id]
            ?? (manager.isReady(model) ? .ready : .notDownloaded)
    }

    private func canDelete(
        _ model: ModelDescriptor,
        state: ModelDownloadManager.DownloadStatus
    ) -> Bool {
        guard !isDeleting(model) else { return false }
        switch state {
        case .ready:
            return manager.isDownloaded(model) || manager.hasPartialFiles(model)
        case .queued, .downloading, .pausing, .paused, .verifying, .failed:
            return true
        case .notDownloaded:
            return manager.hasPartialFiles(model)
        }
    }

    @ViewBuilder
    private func deletableModelRow(_ model: ModelDescriptor) -> some View {
        let state = downloadState(for: model)
        if canDelete(model, state: state) {
            modelRow(model)
                .contentShape(Rectangle())
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        pendingDelete = model
                    } label: {
                        Label("删除模型", systemImage: "trash")
                    }
                    .tint(.red)
                    .accessibilityLabel(Text("删除 \(model.displayName) 的本地模型文件"))
                }
                .contextMenu {
                    if state == .queued {
                        Button {
                            manager.cancelQueued(model)
                        } label: {
                            Label("取消等待", systemImage: "clock.badge.xmark")
                        }
                        Divider()
                    }
                    Button(role: .destructive) {
                        pendingDelete = model
                    } label: {
                        Label("删除模型…", systemImage: "trash")
                    }
                }
                .accessibilityAction(named: Text("删除本地模型文件")) {
                    pendingDelete = model
                }
        } else {
            modelRow(model)
        }
    }

    @ViewBuilder
    private func modelRow(_ model: ModelDescriptor) -> some View {
        let state = downloadState(for: model)

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                modelTitle(model)
                modelDetails(model, state: state)
                HStack {
                    Spacer(minLength: 0)
                    actionRow(model, state: state)
                }
            }
            .padding(.vertical, 4)
        } else {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    modelTitle(model)
                    modelDetails(model, state: state)
                }
                Spacer(minLength: 4)
                actionRow(model, state: state)
            }
            .padding(.vertical, 4)
        }
    }

    private func modelTitle(_ model: ModelDescriptor) -> some View {
        HStack(spacing: 6) {
            Text(model.displayName)
                .font(.body.weight(.semibold))
            if model.isCandidate {
                Text("候选")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.warning)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.warning.opacity(0.14), in: Capsule())
            } else if model.isVision && model.priority == 0 {
                Text("推荐")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.accent.opacity(0.12), in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func modelDetails(
        _ model: ModelDescriptor,
        state: ModelDownloadManager.DownloadStatus
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let status = rowStatus(model, state: state) {
                Text(status.text)
                    .font(.caption)
                    .foregroundStyle(status.color)
                    .lineLimit(status.lineLimit)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(model.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(Self.sizeText(model.totalBytes)) · 内存 ≥ \(Self.memoryText(model.minRAMBytes))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private struct RowStatus {
        let text: String
        let color: Color
        var lineLimit: Int = 2
    }

    private func rowStatus(
        _ model: ModelDescriptor,
        state: ModelDownloadManager.DownloadStatus
    ) -> RowStatus? {
        let compatible = ModelCatalog.isCompatibleWithThisDevice(model)
        let memoryWarning = "本机内存不足，需要 ≥ \(Self.memoryText(model.minRAMBytes))"
        let progress = manager.progress[model.id] ?? 0
        let received = manager.receivedBytes[model.id] ?? 0

        if isDeleting(model) {
            return RowStatus(text: "正在删除模型文件…", color: Color(.secondaryLabel))
        }

        switch state {
        case .downloading:
            return RowStatus(
                text: downloadProgressText(
                    progress: progress,
                    received: received,
                    total: model.totalBytes
                ),
                color: Theme.accent
            )
        case .queued:
            let position = manager.queuePosition(for: model.id) ?? 1
            return RowStatus(text: "等待中 · 第 \(position) 位", color: Color(.secondaryLabel))
        case .pausing:
            return RowStatus(text: "正在暂停…", color: Color(.secondaryLabel))
        case .paused:
            if !compatible { return RowStatus(text: memoryWarning, color: Theme.danger) }
            let progressText = downloadProgressText(
                progress: progress,
                received: received,
                total: model.totalBytes
            )
            return RowStatus(
                text: "已暂停 · \(progressText)",
                color: Color(.secondaryLabel)
            )
        case .verifying:
            return RowStatus(text: "正在校验模型文件…", color: Theme.accent)
        case .failed(let message):
            if !compatible { return RowStatus(text: memoryWarning, color: Theme.danger) }
            return RowStatus(text: failureText(message), color: Theme.danger, lineLimit: 3)
        case .notDownloaded:
            if !compatible { return RowStatus(text: memoryWarning, color: Theme.danger) }
            return nil
        case .ready:
            return compatible ? nil : RowStatus(text: memoryWarning, color: Theme.danger)
        }
    }

    private func downloadProgressText(
        progress: Double,
        received: Int64,
        total: Int64
    ) -> String {
        let percent = Int((min(1, max(0, progress)) * 100).rounded())
        let receivedText = ModelDownloadManager.humanBytes(max(0, received))
        let totalText = ModelDownloadManager.humanBytes(max(0, total))
        return "\(percent)% · \(receivedText) / \(totalText)"
    }

    private func failureText(_ message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "下载失败，可重试或删除未完成文件" : "下载失败：\(trimmed)"
    }

    /// 模型文件按十进制存储，内存门槛按二进制 GiB 表达。
    static func sizeText(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000
        if mb >= 1000 {
            return "\((mb / 1000).formatted(.number.precision(.fractionLength(1)))) GB"
        }
        return "\(Int(mb.rounded())) MB"
    }

    static func memoryText(_ bytes: Int64) -> String {
        let gib = Double(bytes) / 1_073_741_824
        return "\(max(1, Int(gib.rounded()))) GB"
    }

    private func isDeleting(_ model: ModelDescriptor) -> Bool {
        deletingModels.contains(model.id) || manager.deletingModelIds.contains(model.id)
    }

    @ViewBuilder
    private func actionRow(
        _ model: ModelDescriptor,
        state: ModelDownloadManager.DownloadStatus
    ) -> some View {
        let compatible = ModelCatalog.isCompatibleWithThisDevice(model)
        let progress = manager.progress[model.id]
            ?? (manager.isReady(model) ? 1 : 0)

        if isDeleting(model) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 44, height: 44)
                .accessibilityLabel("正在删除 \(model.displayName)")
        } else {
            switch state {
            case .notDownloaded:
                if compatible {
                    Button {
                        manager.enqueue(model)
                    } label: {
                        CircleDownloadButton(
                            icon: "arrow.down",
                            progress: 0,
                            tint: Theme.accent,
                            showsProgress: false
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("下载 \(model.displayName)")
                } else {
                    unavailableLabel
                }

            case .queued:
                Button("等待") {
                    manager.cancelQueued(model)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(Color(.secondaryLabel))
                .frame(minHeight: 44)
                .accessibilityLabel("取消等待 \(model.displayName)")
                .accessibilityHint("轻点可退出等待队列")

            case .downloading:
                Button {
                    Task { await manager.pause(model) }
                } label: {
                    CircleDownloadButton(
                        icon: "pause.fill",
                        progress: progress,
                        tint: Theme.accent
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("暂停下载 \(model.displayName)")
                .accessibilityValue("\(Int((progress * 100).rounded()))%")

            case .pausing:
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("正在暂停 \(model.displayName)")

            case .verifying:
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("正在准备 \(model.displayName)")

            case .paused:
                if compatible {
                    Button {
                        manager.enqueue(model)
                    } label: {
                        CircleDownloadButton(
                            icon: "play.fill",
                            progress: progress,
                            tint: Theme.accent
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("继续下载 \(model.displayName)")
                    .accessibilityValue("已完成 \(Int((progress * 100).rounded()))%")
                } else {
                    unavailableLabel
                }

            case .ready:
                if compatible {
                    if isModelActive(model) {
                        currentUseMarker
                    } else {
                        Button(enableTitle(for: model)) {
                            requestSelect(model)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .tint(Theme.accent)
                        .frame(minHeight: 44)
                        .accessibilityLabel("\(enableTitle(for: model)) \(model.displayName)")
                    }
                } else {
                    unavailableLabel
                }

            case .failed:
                if compatible {
                    Button {
                        manager.enqueue(model)
                    } label: {
                        CircleDownloadButton(
                            icon: "arrow.clockwise",
                            progress: progress,
                            tint: Theme.danger
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("重试下载 \(model.displayName)")
                } else {
                    unavailableLabel
                }
            }
        }
    }

    private var currentUseMarker: some View {
        VStack(spacing: 2) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
            Text("当前使用")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .foregroundStyle(Theme.accent)
        .frame(minWidth: 48, minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前使用")
    }

    private var unavailableLabel: some View {
        Text("不可用")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.danger)
            .frame(minHeight: 44)
    }

    private func enableTitle(for model: ModelDescriptor) -> String {
        if isModelSelected(model) { return "启用" }
        if model.isCandidate { return "试用" }
        return model.isVision ? "使用" : "选用"
    }

    private func requestSelect(_ model: ModelDescriptor) {
        if model.isVision {
            select(model)
        } else {
            pendingTextModel = model
        }
    }

    private func select(_ model: ModelDescriptor) {
        var s = store.settings
        s.ai.selectedModelId = model.id
        s.ai.localEngine = .miniCPMV
        s.ai.mode = .local
        store.updateSettings(s)
    }

    private func deleteModel(_ model: ModelDescriptor) {
        pendingDelete = nil
        guard !isDeleting(model) else { return }
        deletingModels.insert(model.id)
        Task { @MainActor in
            await LocalModelLifecycle.unloadBeforeDeleting(model: model)
            do {
                try await manager.delete(model)
                if store.settings.ai.selectedModelId == model.id {
                    var settings = store.settings
                    settings.ai.selectedModelId = nil
                    if settings.ai.localEngine == .miniCPMV {
                        settings.ai.localEngine = .auto
                    }
                    store.updateSettings(settings)
                }
            } catch {
                deleteFailure = DeletionFailure(
                    modelName: model.displayName,
                    message: deletionFailureText(error)
                )
            }
            deletingModels.remove(model.id)
        }
    }

    private func deletionFailureText(_ error: Error) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "模型文件未能删除，请稍后重试。" : message
    }
}

// MARK: - App Store 风格圆形进度控件
/// App Store 风格圆环控件：圆环显示已保存进度，中心根据当前操作显示下载、暂停、继续或重试。
struct CircleDownloadButton: View {
    let icon: String
    let progress: Double
    let tint: Color
    var showsProgress = true

    private let size: CGFloat = 35

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color(.separator), lineWidth: 3)

            if showsProgress {
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, progress)))
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }

            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .animation(.linear(duration: 0.18), value: progress)
    }
}

#Preview {
    NavigationStack {
        LocalModelView()
            .environment(Store(fileURL: URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("preview-model.json")))
    }
}
