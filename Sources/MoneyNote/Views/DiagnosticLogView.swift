import SwiftUI

// MARK: - 诊断日志页（设置 → 关于 → 诊断日志）
//
// 展示整个 App 的运行诊断：启动、数据读写、设置变更、AI 识别、模型下载、导入导出、错误等。
// 支持按分类筛选、复制、清空，便于真机无 Mac 时反馈问题。
struct DiagnosticLogView: View {
    @Environment(Store.self) private var store
    @State private var log = DiagnosticLog.shared
    @State private var modelManager = ModelDownloadManager.shared
    @State private var copied = false
    @State private var filter: DiagCategory? = nil
    @State private var exportURL: URL? = nil
    @State private var showExportSheet = false
    @State private var showClearConfirm = false
    @State private var exportErrorMessage: String?

    private var filtered: [DiagnosticLog.Entry] {
        guard let filter else { return log.entries }
        return log.entries.filter { $0.category == filter }
    }

    private var exportErrorPresented: Binding<Bool> {
        Binding(
            get: { exportErrorMessage != nil },
            set: { isPresented in
                if !isPresented { exportErrorMessage = nil }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            privacyNoticeBar
            Group {
                if log.entries.isEmpty {
                    ContentUnavailableView(
                        "暂无日志",
                        systemImage: "doc.text",
                        description: Text("App 运行日志会显示在这里：启动、数据读写、设置变更、AI 识别、模型下载等。")
                    )
                } else {
                    VStack(spacing: 0) {
                        filterBar
                        if filtered.isEmpty {
                            ContentUnavailableView(
                                "该分类暂无日志",
                                systemImage: "line.3.horizontal.decrease.circle",
                                description: Text("切换其他分类，或点「全部」查看所有日志。")
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            List {
                                ForEach(filtered) { entry in
                                    row(entry)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("更多", systemImage: "ellipsis.circle") {
                    Button {
                        UIPasteboard.general.string = makeExportReport()
                        copied = true
                    } label: {
                        Label("复制脱敏报告", systemImage: "doc.on.doc")
                    }
                    Button {
                        exportLogFile()
                    } label: {
                        Label("导出脱敏报告…", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清空", systemImage: "trash")
                            .foregroundStyle(Theme.danger)
                    }
                    .disabled(log.entries.isEmpty)
                }
                .labelStyle(.iconOnly)
            }
        }
        .confirmationDialog(
            "清空全部日志？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) {
                log.clear()
                filter = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除全部诊断日志。此操作不可撤销。")
        }
        .alert("导出失败", isPresented: exportErrorPresented) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(exportErrorMessage ?? "无法写入日志文件，请稍后重试。")
        }
        .sheet(isPresented: $showExportSheet) {
            if let url = exportURL {
                VStack(spacing: 16) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(Theme.income)
                        .accessibilityHidden(true)
                    Text("脱敏诊断报告已生成")
                        .font(.headline)
                    Text(url.lastPathComponent)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("已脱敏但仍请检查后再分享。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    ShareLink(item: url) {
                        Label("分享 / 保存报告…", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button("完成") { showExportSheet = false }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                }
                .padding(24)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
        .overlay(alignment: .bottom) {
            if copied {
                Text("已复制脱敏报告，请检查后分享")
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 20)
                    .transition(.opacity)
                    .task {
                        try? await Task.sleep(for: .seconds(1.5))
                        withAnimation { copied = false }
                    }
            }
        }
    }

    // MARK: - 导出文件
    private func makeExportReport() -> String {
        log.exportReport(store: store, modelManager: modelManager)
    }

    /// 把完整脱敏报告写成临时 .txt 文件，弹 ShareLink 让用户分享/保存
    private func exportLogFile() {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let name = "MoneyNote-诊断日志-\(fmt.string(from: Date())).txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        if let previousURL = exportURL,
           previousURL.deletingLastPathComponent() == FileManager.default.temporaryDirectory {
            try? FileManager.default.removeItem(at: previousURL)
        }
        do {
            try makeExportReport().write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
            showExportSheet = true
        } catch {
            diagLog("DiagnosticLogView", "导出诊断日志失败: \(error.localizedDescription)", category: .error, level: .error)
            let detail = DiagnosticRedactor().clean(
                error.localizedDescription,
                limit: 180
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            exportErrorMessage = detail.isEmpty
                ? "无法写入临时日志文件，请稍后重试。"
                : "无法写入临时日志文件：\(detail)"
        }
    }

    // MARK: - 隐私提示
    private var privacyNoticeBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "lock.shield")
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("已脱敏但仍请检查后再分享。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.08))
        .accessibilityElement(children: .combine)
    }

    // MARK: - 分类筛选条
    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "全部", count: log.entries.count, active: filter == nil) { filter = nil }
                ForEach(DiagCategory.allCases) { cat in
                    let n = log.count(in: cat)
                    if n > 0 {
                        chip(title: cat.rawValue, count: n, active: filter == cat) {
                            filter = (filter == cat) ? nil : cat
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func chip(title: String, count: Int, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                Text("\(count)").opacity(0.6).monospacedDigit()
            }
            .font(.caption.weight(active ? .semibold : .regular))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(active ? Theme.accent.opacity(0.18) : Color(.tertiarySystemFill), in: Capsule())
            .foregroundStyle(active ? Theme.accent : .primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: - 单条日志
    private func row(_ entry: DiagnosticLog.Entry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(entry.category.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(categoryColor(entry.category))
                Text(entry.tag)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(levelColor(entry.level))
                if entry.level != .info && entry.level != .debug {
                    Text(entry.level.rawValue)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(levelColor(entry.level))
                }
                Spacer()
                Text(entry.time, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            Text(entry.message)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(entry.level == .error ? Theme.danger : .primary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }

    private func categoryColor(_ c: DiagCategory) -> Color {
        switch c {
        case .app: return .secondary
        case .data: return .blue
        case .settings: return .purple
        case .ai: return Theme.accent
        case .model: return .teal
        case .io: return .indigo
        case .error: return Theme.danger
        }
    }

    private func levelColor(_ level: DiagLevel) -> Color {
        switch level {
        case .error: return Theme.danger
        case .warn: return Theme.warning
        case .info, .debug: return Theme.accent
        }
    }
}

#Preview {
    NavigationStack {
        DiagnosticLogView()
            .environment(Store(fileURL: URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("preview-diagnostic-log.json")))
    }
}
