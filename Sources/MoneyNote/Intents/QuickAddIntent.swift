import AppIntents
import Foundation

// MARK: - 快捷指令：一句话记一笔（自动分类）
/// 通过 Siri / 快捷指令 / 聚焦 调用，快速记一笔账（自动归类）。
@available(iOS 16.0, *)
struct QuickAddTransactionIntent: AppIntent {
    static let title: LocalizedStringResource = "记一笔"
    static let description = IntentDescription("用一句话快速记账，自动归类。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "备注", description: "例如：午饭 美团")
    var note: String

    @Parameter(title: "金额（元）")
    var amount: Double

    @Parameter(title: "类型", default: .expense)
    var type: QuickAddType

    static var parameterSummary: some ParameterSummary {
        Summary("记一笔 \(\.$note) \(\.$amount) 元") {
            \.$type
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let amountText = String(amount)
        let store = SharedStore.shared
        let processor = QuickAddInboxProcessor(
            ledger: store,
            inbox: .shared
        )

        guard let signedCents = LedgerEntityResolver.cents(fromYuan: amount),
              abs(signedCents) > 0 else {
            do {
                let result = try processor.recordRejectedNew(
                    note: note,
                    amountText: amountText,
                    type: type.txType,
                    origin: .appIntent,
                    reasons: ["金额无效，请输入大于 0 的金额。"]
                )
                return .result(
                    dialog: "金额无效，已保存到 QuickAdd 收件箱（请求 \(Self.reference(for: result.record.id))），请打开 MoneyNote 修改后重试。"
                )
            } catch {
                return .result(dialog: "金额无效，且保存到 QuickAdd 收件箱失败：\(error.localizedDescription)")
            }
        }

        do {
            let result = try await processor.submitNew(
                note: note,
                amountText: amountText,
                type: type.txType,
                origin: .appIntent
            )
            let reference = Self.reference(for: result.record.id)
            switch result {
            case .completed(let record, let replayed):
                guard let receipt = record.receipt else {
                    return .result(dialog: "收件箱记录缺少入账回执（请求 \(reference)），请打开 MoneyNote 核对。")
                }
                let transaction = store.transactions.first(where: { $0.id == receipt.transactionId })
                    ?? receipt.transaction
                let categoryName = store.category(transaction.categoryId)?.name ?? "未分类"
                let displayNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
                let summaryNote = displayNote.isEmpty ? "无备注" : displayNote
                let prefix = replayed ? "命中此前入账记录" : "本次新入账"
                return .result(
                    dialog: "\(prefix)：\(summaryNote) \(Money.display(receipt.entry.amountCents)) 元，分类 \(categoryName)。请求 \(reference)。"
                )
            case .pendingReview(let record):
                let detail = record.reasons.first ?? "字段不完整或存在歧义"
                return .result(
                    dialog: "已保存到 QuickAdd 收件箱（请求 \(reference)，等待核对）：\(detail) 请打开 MoneyNote 补全后确认。"
                )
            case .failed(let record):
                let detail = record.lastError
                    ?? record.reasons.first
                    ?? "账目未通过校验"
                return .result(
                    dialog: "未入账，已保存为失败请求（请求 \(reference)）：\(detail) 请打开 MoneyNote 修改后重试。"
                )
            case .conflict(let record):
                let detail = record.lastError
                    ?? record.reasons.first
                    ?? "提交发生冲突"
                return .result(
                    dialog: "提交发生冲突，已保留请求（请求 \(reference)）：\(detail) 请打开 MoneyNote 核对后重试。"
                )
            case .busy:
                return .result(dialog: "这笔请求正在处理中（请求 \(reference)），请稍后打开 MoneyNote 查看结果。")
            case .stale:
                return .result(dialog: "请求状态已变化（请求 \(reference)），原记录已保留，请打开 MoneyNote 查看最新状态。")
            case .superseded:
                return .result(dialog: "这笔请求已另存为新请求（原请求 \(reference)），请打开 MoneyNote 查看核对结果。")
            }
        } catch {
            return .result(dialog: "保存到 QuickAdd 收件箱失败：\(error.localizedDescription)")
        }
    }

    private static func reference(for id: String) -> String {
        guard id.count > 18 else { return id }
        return "\(id.prefix(12))…\(id.suffix(6))"
    }
}

// MARK: - 快捷指令参数类型
enum QuickAddType: String, AppEnum {
    case expense = "支出"
    case income = "收入"

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "类型" }
    static var caseDisplayRepresentations: [QuickAddType: DisplayRepresentation] {
        [.expense: "支出", .income: "收入"]
    }

    var txType: TxType { self == .income ? .income : .expense }
}

// MARK: - 应用快捷指令聚合
@available(iOS 16.0, *)
struct MoneyNoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: QuickAddTransactionIntent(),
            phrases: [
                "用 \(.applicationName) 记一笔",
                "在 \(.applicationName) 记账",
            ],
            shortTitle: "记一笔",
            systemImageName: "plus.circle"
        )
    }
}

// MARK: - 共享 Store 单例（供 Intents 使用）
/// App Intents 在独立上下文执行，需要独立持有 Store 实例；
/// Store 使用同一 ApplicationSupport/moneynote.json，读写一致。
@MainActor
final class SharedStore {
    static let shared = Store()
}
