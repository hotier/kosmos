import SwiftUI

// MARK: - 诊断日志页（设置 → 关于 → 诊断日志）
//
// 展示 AI 识别链路日志：模型加载、原始输出、解析笔数、耗时等。
// 支持复制全部 / 清空，便于真机无 Mac 时反馈问题。
struct DiagnosticLogView: View {
    @State private var log = DiagnosticLog.shared
    @State private var copied = false

    var body: some View {
        Group {
            if log.entries.isEmpty {
                ContentUnavailableView(
                    "暂无日志",
                    systemImage: "doc.text",
                    description: Text("去做一次截图记账，识别过程中的模型加载、原始输出、解析结果会显示在这里。")
                )
            } else {
                List {
                    ForEach(log.entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(entry.tag)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Theme.accent)
                                Spacer()
                                Text(entry.time, style: .time)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                            }
                            Text(entry.message)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = log.exportText()
                        copied = true
                    } label: {
                        Label("复制全部", systemImage: "doc.on.doc")
                    }
                    Button(role: .destructive) {
                        log.clear()
                    } label: {
                        Label("清空", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .overlay(alignment: .bottom) {
            if copied {
                Text("已复制到剪贴板")
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 20)
                    .transition(.opacity)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            withAnimation { copied = false }
                        }
                    }
            }
        }
    }
}

#Preview {
    NavigationStack { DiagnosticLogView() }
}
