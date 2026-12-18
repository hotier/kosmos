import SwiftUI
import UniformTypeIdentifiers

// MARK: - 数据管理（独立页）
/// 从原设置页拆出的独立「数据管理」页：流水统计、导出 CSV、导入 CSV、清空数据。
struct DataManageView: View {
    @Environment(Store.self) private var store

    @State private var exportDocument: CSVExportDocument?
    @State private var showExporter = false
    @State private var showWipeAlert = false
    @State private var showImporter = false
    @State private var operationAlert: OperationAlert?

    private var operationAlertPresented: Binding<Bool> {
        Binding(
            get: { operationAlert != nil },
            set: { isPresented in
                if !isPresented { operationAlert = nil }
            }
        )
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("流水总数") {
                    Text("\(store.transactions.count) 笔")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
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
                        .foregroundStyle(Theme.danger)
                }
                .alert("清空所有数据？", isPresented: $showWipeAlert) {
                    Button("取消", role: .cancel) {}
                    Button("清空", role: .destructive) { store.wipe() }
                } message: {
                    Text("将删除全部流水、自定义分类、账户与账本，恢复为初始状态。此操作不可撤销。")
                }
            } header: {
                Text("危险操作")
            } footer: {
                Text("将删除全部流水、自定义分类、账户与账本，恢复为初始状态。此操作不可撤销。")
            }
        }
        .navigationTitle("数据管理")
        .navigationBarTitleDisplayMode(.large)
        .alert(operationAlertTitle, isPresented: operationAlertPresented) {
            Button("好的", role: .cancel) {}
        } message: {
            operationAlertMessage
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .commaSeparatedText,
            defaultFilename: "MoneyNote-\(Self.dateStamp())"
        ) { result in
            handleExport(result)
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.commaSeparatedText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
    }

    // MARK: 提示
    private var operationAlertTitle: String {
        switch operationAlert {
        case .importResult(let result):
            if result.imported == 0 && result.failed == 0 { return "未导入任何记录" }
            guard result.failed > 0 else { return "导入完成" }
            return result.imported == 0 ? "导入失败" : "部分导入失败"
        case .failure(let title, _):
            return title
        case nil:
            return ""
        }
    }

    private var operationAlertMessage: Text {
        switch operationAlert {
        case .importResult(let result):
            return importResultMessage(result)
        case .failure(_, let message):
            return Text(message)
        case nil:
            return Text("")
        }
    }

    private func importResultMessage(_ result: ImportResult) -> Text {
        if result.imported == 0 && result.failed == 0 {
            return Text("没有找到可导入的记录，请检查 CSV 的表头与内容。")
        }
        if result.imported == 0 {
            var message = AttributedString("失败 \(result.failed) 笔。")
            message.foregroundColor = Theme.danger
            return Text(message)
        }
        let failure = "失败 \(result.failed) 笔。"
        var message = AttributedString("成功导入 \(result.imported) 笔，\(failure)")
        if result.failed > 0, let range = message.range(of: failure) {
            message[range].foregroundColor = Theme.danger
        }
        return Text(message)
    }

    // MARK: 导出
    private func generateExport() {
        exportDocument = CSVExportDocument(csv: store.exportCSV())
        showExporter = true
    }

    private func handleExport(_ result: Result<URL, Error>) {
        exportDocument = nil
        guard case .failure(let error) = result, !isCancellation(error) else { return }
        operationAlert = .failure(
            title: "导出失败",
            message: "无法导出 CSV 文件：\(errorDescription(error))"
        )
    }

    // MARK: 导入
    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            guard !isCancellation(error) else { return }
            operationAlert = .failure(
                title: "导入失败",
                message: "无法选择 CSV 文件：\(errorDescription(error))"
            )
        case .success(let urls):
            guard let url = urls.first else {
                operationAlert = .failure(
                    title: "导入失败",
                    message: "未选择有效的 CSV 文件，请重试。"
                )
                return
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    operationAlert = .failure(
                        title: "导入失败",
                        message: "所选文件不是有效的 UTF-8 编码文本，请检查文件编码后重试。"
                    )
                    return
                }
                let outcome = store.importCSV(text)
                operationAlert = .importResult(ImportResult(imported: outcome.imported, failed: outcome.failed))
            } catch {
                operationAlert = .failure(
                    title: "导入失败",
                    message: "无法读取「\(url.lastPathComponent)」：\(errorDescription(error))"
                )
            }
        }
    }

    private func errorDescription(_ error: Error) -> String {
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? "请稍后重试。" : description
    }

    private func isCancellation(_ error: Error) -> Bool {
        if let cocoaError = error as? CocoaError {
            return cocoaError.code == .userCancelled
        }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }

    private static func dateStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}

// MARK: - 导出文档
private struct CSVExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }

    let csv: String

    init(csv: String) {
        self.csv = csv
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let csv = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.csv = csv
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(csv.utf8))
    }
}

private enum OperationAlert {
    case importResult(ImportResult)
    case failure(title: String, message: String)
}

// MARK: - 导入结果
struct ImportResult: Identifiable {
    let id = UUID()
    let imported: Int
    let failed: Int
}
