import Foundation

/// 助手执行器所需的最小账本能力边界。
/// `Store` 仍是唯一可观察状态源；这层协议只用于解耦执行器并提供确定性测试替身。
@MainActor
protocol AssistantLedgerAccess: EntryCatalogAccess {
    var transactions: [Transaction] { get }
    var categories: [Category] { get }
    var accounts: [Account] { get }
    var currentBookId: String { get }
    var currentBookName: String { get }
    var currentTransactions: [Transaction] { get }

    func currentMonth() -> String
    func category(_ id: String) -> Category?
    func categories(of type: TxType) -> [Category]
    func account(_ id: String?) -> Account?
    func summary(month: String) -> (income: Int, expense: Int)
    func summary(start: String, end: String) -> (income: Int, expense: Int)
    func categoryBreakdown(start: String, end: String,
                           type: TxType) -> [(category: Category?, amount: Int)]
    func topTransactions(start: String, end: String,
                         type: TxType, limit: Int) -> [Transaction]
    func transactions(inStart start: String, end: String) -> [Transaction]
    func search(_ query: String, allBooks: Bool) -> [Transaction]
    func accountBalance(_ accountId: String) -> Int
    func totalBalance() -> Int
    func budget(month: String) -> Budget?
    func add(_ tx: Transaction)
    func update(_ tx: Transaction)
    func delete(_ id: String)
    func setBudget(_ budget: Budget)
}
