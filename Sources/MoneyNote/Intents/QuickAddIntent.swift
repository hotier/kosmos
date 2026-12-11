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
        let cents = Int((abs(amount) * 100).rounded())
        guard cents > 0 else {
            return .result(dialog: "金额无效，请输入大于 0 的金额。")
        }
        // 复用 App 内的 Store（同一 JSON 存储路径，保证一致）
        let store = SharedStore.shared
        let tx = store.quickAdd(note: note, amountCents: cents, type: type.txType)
        let categoryName = store.category(tx.categoryId)?.name ?? "未分类"
        return .result(dialog: "已记一笔：\(note) \(Money.display(cents)) 元，分类 \(categoryName)。")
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
