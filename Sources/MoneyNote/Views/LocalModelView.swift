import SwiftUI

// MARK: - 离线模型管理页
//
// 用户在此手动下载/启用/删除离线小模型（MiniCPM-V 4.6）。
// 模型绝不打包进安装包；未下载时「本地」自动降级到系统模型/规则引擎。
//
// Phase 1 版本：展示模型组、文件大小、状态、删除；
// 下载按钮已接入 ModelDownloadManager（Phase 2 完善下载/进度/校验）。
struct LocalModelView: View {
    @Environment(Store.self) private var store
    @State private var manager = ModelDownloadManager.shared

    var body: some View {
        Form {
            Section {
                ForEach(ModelCatalog.builtin) { model in
                    modelRow(model)
                }
            } header: {
                Text("视觉模型（按推荐优先级）")
            } footer: {
                Text("均支持截图识别记账，也可文字记账。按性能与内存占用排序，全部体积小于 2GB。离线模型不随安装包分发，需在此下载；未下载时自动使用系统模型或规则引擎。")
            }

            Section {
                LabeledContent("推理后端", value: LlamaBridge.shared.isLoaded ? "llama.cpp 已加载（模型就绪）" : "llama.cpp（未加载模型，自动降级）")
                LabeledContent("已占用空间", value: ModelDownloadManager.humanBytes(
                    ModelCatalog.builtin.reduce(0) { $0 + manager.diskUsage($1) }
                ))
            } header: {
                Text("状态")
            } footer: {
                Text("视觉模型需 LLM 主体 + 视觉投影层(mmproj)两个文件齐全才可启用。低配机型可能因内存不足无法启用大模型。")
            }
        }
        .navigationTitle("离线模型")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { manager.refreshAll() }
    }

    @ViewBuilder
    private func modelRow(_ model: ModelDescriptor) -> some View {
        let ready = manager.isReady(model)
        let state = manager.status[model.id] ?? (ready ? .ready : .notDownloaded)

        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.displayName)
                    .font(.body.weight(.medium))

                // 说明行：下载中显示百分比，其余显示「特点 · 存储 · 内存」
                if case .downloading = state {
                    Text("正在下载 \(Int((manager.progress[model.id] ?? 0) * 100))%")
                        .font(.caption)
                        .foregroundStyle(Theme.accent)
                } else if case .verifying = state {
                    Text("正在校验…")
                        .font(.caption)
                        .foregroundStyle(Theme.accent)
                } else if case .paused = state {
                    Text("已暂停 · 点「继续」续传或删除")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if case .failed = state {
                    Text("下载失败，点右侧重试")
                        .font(.caption)
                        .foregroundStyle(Theme.expense)
                } else {
                    Text("\(model.detail) · \(Self.sizeText(model.totalBytes)) · 内存 ≥\(Self.sizeText(model.minRAMBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            actionRow(model, state: state)
        }
        .padding(.vertical, 6)
    }

    /// 整数存储大小（如 553 MB / 1.5 GB）
    static func sizeText(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000
        if mb >= 1000 {
            return String(format: "%.1f GB", mb / 1000)
        }
        return "\(Int(mb.rounded())) MB"
    }

    @ViewBuilder
    private func actionRow(_ model: ModelDescriptor, state: ModelDownloadManager.DownloadStatus) -> some View {
        // App Store 风格右侧：未下载=「下载」胶囊；下载中=圆环进度；就绪=「打开」胶囊。
        HStack(spacing: 10) {
            switch state {
            case .notDownloaded:
                Button {
                    Task { await manager.download(model) }
                } label: {
                    pillButton("下载", bg: Theme.accent, fg: .white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("下载")

            case .downloading, .verifying:
                Button {
                    manager.cancel()
                } label: {
                    CircleDownloadButton(icon: "pause.fill",
                                         progress: manager.progress[model.id] ?? 0,
                                         tint: Theme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("暂停下载")

            case .paused:
                Button {
                    Task { await manager.download(model) }
                } label: {
                    pillButton("继续", bg: Theme.accent, fg: .white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("继续下载")

                Button(role: .destructive) {
                    manager.delete(model)
                    if store.settings.ai.selectedModelId == model.id {
                        var s = store.settings
                        s.ai.selectedModelId = nil
                        store.updateSettings(s)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.footnote)
                        .foregroundStyle(Theme.expense)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除未完成的模型")

            case .ready:
                let using = store.settings.ai.selectedModelId == model.id
                Button {
                    select(model)
                } label: {
                    pillButton(using ? "使用中" : "打开",
                               bg: Color(.tertiarySystemFill),
                               fg: using ? .secondary : Theme.accent)
                }
                .buttonStyle(.plain)
                .disabled(using)
                .accessibilityLabel(using ? "使用中" : "打开")

                Button(role: .destructive) {
                    manager.delete(model)
                    if store.settings.ai.selectedModelId == model.id {
                        var s = store.settings
                        s.ai.selectedModelId = nil
                        store.updateSettings(s)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.footnote)
                        .foregroundStyle(Theme.expense)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除")

            case .failed:
                Button {
                    Task { await manager.download(model) }
                } label: {
                    pillButton("重试", bg: Theme.expense.opacity(0.15), fg: Theme.expense)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重试下载")
            }
        }
    }

    private func pillButton(_ title: String, bg: Color, fg: Color) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(fg)
            .frame(minWidth: 64, minHeight: 30)
            .padding(.horizontal, 6)
            .background(bg, in: Capsule())
    }

    private func select(_ model: ModelDescriptor) {
        var s = store.settings
        s.ai.selectedModelId = model.id
        s.ai.localEngine = .miniCPMV
        s.ai.mode = .local
        store.updateSettings(s)
    }
}

// MARK: - App Store 风格圆形下载控件
/// progress==nil：纯图标圆（下载/重试）；progress!=nil：环形进度 + 中心图标（暂停）
struct CircleDownloadButton: View {
    let icon: String
    let progress: Double?
    let tint: Color

    private let size: CGFloat = 30

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(.tertiarySystemFill))

            if let progress {
                // 环形进度
                Circle()
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1.5)
            }

            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
    }
}

#Preview {
    NavigationStack {
        LocalModelView()
            .environment(Store(fileURL: URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("preview-model.json")))
    }
}
