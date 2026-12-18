import Foundation

struct BillInfo {
    var amount: Double?
    var time: String?
    var merchant: String?
    var productName: String?
    var note: String?
    var category: String?
    var type: TxType = .expense
    var account: String?
    var fromAccount: String?
    var toAccount: String?
    var tags: [String] = []
    var currency: String?
    var confidence: Double = 0.8
    var evidence: [CaptureEvidence] = []
    var editedFields: Set<EntryField> = []

    mutating func markUserEdit(_ field: EntryField) {
        editedFields.insert(field)
        evidence.removeAll { $0.field == field }
    }
}

@MainActor
protocol EntryCatalogAccess: EntryCommitLedgerAccess {
    var entryCatalog: LedgerCatalog { get }
}

@MainActor
final class Store {
    private(set) var revision = 0
    private(set) var transactions: [Transaction] = []

    func seed(_ transactions: [Transaction]) {
        self.transactions = transactions
    }

    func add(_ transaction: Transaction) {
        transactions.insert(transaction, at: 0)
        revision &+= 1
    }

    func delete(_ id: String) {
        transactions.removeAll { $0.id == id }
        revision &+= 1
    }

    func flush() async -> Bool {
        true
    }

    func synchronizeExternalChanges() -> Bool {
        true
    }
}
