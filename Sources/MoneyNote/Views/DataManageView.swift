import SwiftUI
import UniformTypeIdentifiers

// MARK: - 数据管理（独立页）
/// 从原设置页拆出的独立「数据管理」页：流水统计、导出 CSV、导入 CSV、清空数据。
struct DataManageView: View {
    @Environment(Store.self) private var store

    @State private var exportURL: URL?
    @State private var showWipeAlert = false
    @State private var showImporter = false
    @State private var importResult: ImportResult?
    @State private var showImportAlert = false

    var body: some View {
        Form {
            Section {
                LabeledContent("流水总数") {
                    Text("\(store.transactions.count) 笔")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if let url = exportURL {
                    ShareLink(item: url) {
                        Label("分享 CSV 文件", systemImage: "square.and.arrow.up")
                    }
                }
                Button {
                    generateExport()
                } label: {
                    Label("导出 CSV", systemImage: "doc.text")
                }

                Button {
                    showImporter = true
                } label: {
                    Label("导入 CSV", systemImage: "square.and.arrow.down")
                }
            } header: {
                Text("导入导出")
            } footer: {
                Text("导出内容为当前账本的流水记录（UTF-8 BOM，Excel 可直接打开）。导入 CSV 需包含日期、类型、分类、金额等列，导入结果仅写入当前账本。")
            }

            Section {
                Button(role: .destructive) {
                    showWipeAlert = true
                } label: {
                    Label("清空数据", systemImage: "trash")
                        .foregroundStyle(Theme.expense)
                }
            } header: {
                Text("危险操作")
            } footer: {
                Text("将删除全部流水、自定义分类、账户与账本，恢复为初始状态。此操作不可撤销。")
            }
        }
        .navigationTitle("数据管理")
        .navigationBarTitleDisplayMode(.large)
        .alert("清空所有数据？", isPresented: $showWipeAlert) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { store.wipe() }
        } message: {
            Text("将删除全部流水、自定义分类、账户与账本，恢复为初始状态。此操作不可撤销。")
        }
        .alert("导入完成", isPresented: $showImportAlert, presenting: importResult) { _ in
            Button("好的", role: .cancel) {}
        } message: { result in
            Text("成功导入 \(result.imported) 笔，失败 \(result.failed) 笔。")
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.commaSeparatedText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
    }

    // MARK: 导出
    private func generateExport() {
        let csv = store.exportCSV()
        let filename = "MoneyNote-\(Self.dateStamp()).csv"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
        } catch {
            exportURL = nil
        }
    }

    // MARK: 导入
    private func handleImport(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return }
        let outcome = store.importCSV(text)
        importResult = ImportResult(imported: outcome.imported, failed: outcome.failed)
        showImportAlert = true
    }

    private static func dateStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}

// MARK: - 导入结果
struct ImportResult: Identifiable {
    let id = UUID()
    let imported: Int
    let failed: Int
}
