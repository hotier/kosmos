import Foundation

@MainActor
final class InboxTestLedger: EntryCatalogAccess {
    private let baseCatalog: LedgerCatalog
    var revision = 0
    var transactions: [Transaction] = []
    var flushSucceeds = true

    var entryCatalog: LedgerCatalog {
        var catalog = baseCatalog
        catalog.transactions = transactions
        return catalog
    }

    init(catalog: LedgerCatalog = .defaults) {
        self.baseCatalog = catalog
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
        flushSucceeds
    }

    func synchronizeExternalChanges() -> Bool {
        true
    }
}

enum InboxTestFixtures {
    static let now = date("2026-12-16T04:00:00Z")

    static func date(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        guard let date = formatter.date(from: iso) else {
            fatalError("Invalid test date: \(iso)")
        }
        return date
    }

    static func entryDate(for date: Date = now) -> EntryDate {
        EntryDate(value: date, precision: .minute, timeZone: .current)
    }

    static func validExpenseInput(
        amountCents: Int = 3_550,
        merchant: String = "午饭 美团",
        note: String = "午饭 美团",
        categoryId: String = "exp_food",
        accountId: String = "acc_alipay",
        date: Date = now
    ) -> ExplicitEntryInput {
        var input = ExplicitEntryInput()
        input.amountCents = amountCents
        input.type = .expense
        input.date = entryDate(for: date)
        input.bookId = "book_daily"
        input.categoryId = categoryId
        input.accountId = accountId
        input.merchant = merchant
        input.note = note
        return input
    }

    static func temporaryDirectory(_ label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("moneynote-quickadd-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }
}

enum InboxHarnessChild {
    static func run(_ arguments: [String]) -> Int32 {
        guard let mode = arguments.first else {
            print("error missing-mode")
            return 2
        }
        do {
            switch mode {
            case "--child-claim":
                return try runClaim(Array(arguments.dropFirst()))
            case "--child-enqueue":
                return try runEnqueue(Array(arguments.dropFirst()))
            default:
                print("error unknown-mode \(mode)")
                return 2
            }
        } catch {
            print("error \(error.localizedDescription)")
            return 1
        }
    }

    private static func runClaim(_ arguments: [String]) throws -> Int32 {
        guard arguments.count >= 4,
              let expectedRevision = Int(arguments[2]),
              let timestamp = TimeInterval(arguments[3]) else {
            print("error invalid-claim-arguments")
            return 2
        }
        if arguments.count >= 5 {
            waitForBarrier(arguments[4])
        }

        let store = QuickAddInboxStore(
            fileURL: URL(fileURLWithPath: arguments[0])
        )
        let result = try store.claim(
            id: arguments[1],
            expectedRevision: expectedRevision,
            explicitInput: ExplicitEntryInput(),
            now: Date(timeIntervalSince1970: timestamp)
        )
        switch result {
        case .claimed(let record, let token):
            print("claimed \(token) \(record.revision)")
        case .busy(let record):
            print("busy \(record.revision)")
        case .stale(let record):
            print("stale \(record.revision)")
        case .alreadyCompleted(let record):
            print("alreadyCompleted \(record.revision)")
        case .notFound:
            print("notFound")
        }
        return 0
    }

    private static func runEnqueue(_ arguments: [String]) throws -> Int32 {
        guard arguments.count >= 3,
              let timestamp = TimeInterval(arguments[2]) else {
            print("error invalid-enqueue-arguments")
            return 2
        }
        if arguments.count >= 4 {
            waitForBarrier(arguments[3])
        }

        let id = arguments[1]
        let date = Date(timeIntervalSince1970: timestamp)
        let request = QuickAddInboxRequest(
            id: id,
            idempotencyKey: "quickadd:\(id)",
            createdAt: date,
            origin: .inApp,
            note: "并发 \(id)",
            amountText: "18.00",
            type: .expense
        )
        let store = QuickAddInboxStore(
            fileURL: URL(fileURLWithPath: arguments[0])
        )
        let result = try store.enqueue(request, now: date)
        print(result.inserted ? "inserted \(result.record.id)" : "existing \(result.record.id)")
        return 0
    }

    private static func waitForBarrier(_ path: String) {
        let deadline = Date().addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: path), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
    }
}
