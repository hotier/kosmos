#if DEBUG
import Foundation

struct DebugBridgeHealthPayload: Codable, Sendable {
    let ok: Bool
    let service: String
    let version: Int
    let generatedAtMilliseconds: Int64
}

struct DebugBridgeStatePayload: Codable, Sendable {
    let schemaVersion: Int
    let generatedAtMilliseconds: Int64
    let revision: Int
    let currentPage: String
    let scenePhase: String
    let bridge: DebugBridgeConnectionPayload
    let app: DebugBridgeAppPayload
    let ledger: DebugBridgeLedgerPayload
    let ai: DebugBridgeAIPayload
    let settings: DebugBridgeSettingsPayload
}

struct DebugBridgeConnectionPayload: Codable, Sendable {
    let enabled: Bool
    let listening: Bool
    let port: UInt16?
    let lastError: String?
    let lastMemoryWarningAtMilliseconds: Int64?
}

struct DebugBridgeAppPayload: Codable, Sendable {
    let version: String
    let build: String
    let operatingSystem: String
    let deviceModel: String
}

struct DebugBridgeLedgerPayload: Codable, Sendable {
    let transactionCount: Int
    let categoryCount: Int
    let accountCount: Int
    let bookCount: Int
    let budgetCount: Int
    let recurringRuleCount: Int
    let savingsGoalCount: Int
    let hasUnsavedChanges: Bool
    let persistenceIssue: String?
    let currentBook: DebugBridgeBookPayload
    let books: [DebugBridgeBookPayload]
    let recentTransactions: [DebugBridgeTransactionPayload]
    let transactionsTruncated: Bool
}

struct DebugBridgeBookPayload: Codable, Sendable {
    let id: String
    let name: String
    let currency: String
    let transactionCount: Int
    let incomeCents: Int
    let expenseCents: Int
    let transferCents: Int
}

struct DebugBridgeTransactionPayload: Codable, Sendable {
    let id: String
    let bookId: String
    let type: String
    let amountCents: Int
    let categoryId: String
    let categoryName: String?
    let accountId: String?
    let accountName: String?
    let merchant: String
    let productName: String?
    let note: String?
    let date: String
    let tags: [String]
    let createdAt: Double
    let location: String?
    let discountCents: Int
    let refundCents: Int
    let isReimbursable: Bool
    let hasReceipt: Bool
}

struct DebugBridgeSettingsPayload: Codable, Sendable {
    let aiMode: String
    let localEngine: String
    let selectedModelID: String?
    let selectedModelName: String?
    let cloudModel: String
    let cloudKeyConfigured: Bool
    let cloudEndpointConfigured: Bool
    let locationEnabled: Bool
    let theme: String
}

struct DebugBridgeAIPayload: Codable, Sendable {
    let selectedModelID: String?
    let selectedModelName: String?
    let loadedModelID: String?
    let loadedModelName: String?
    let assistantRunning: Bool
    let assistantCommitting: Bool
    let thinkingMode: Bool
    let pendingImageCount: Int
    let pendingConfirmation: Bool
    let messageCount: Int
    let currentTaskID: String?
    let currentTaskStatus: String?
    let traceRevision: UInt64
    let models: [DebugBridgeModelPayload]
}

struct DebugBridgeModelPayload: Codable, Sendable {
    let id: String
    let name: String
    let capability: String
    let ready: Bool
    let status: String
    let progress: Double?
    let downloadQueuePosition: Int?
    let downloadedBytes: Int64
    let totalBytes: Int64
}

struct DebugBridgeLogEntryPayload: Codable, Sendable {
    let id: String
    let timeMilliseconds: Int64
    let category: String
    let level: String
    let tag: String
    let message: String
}

struct DebugBridgeLogsPayload: Codable, Sendable {
    let generatedAtMilliseconds: Int64
    let cursorMilliseconds: Int64
    let entries: [DebugBridgeLogEntryPayload]
    let truncatedMessages: Bool
}

struct DebugBridgeEventPayload: Codable, Sendable {
    let version: UInt64
    let revision: Int
    let traceRevision: UInt64
    let logCursorMilliseconds: Int64
    let currentPage: String
    let generatedAtMilliseconds: Int64
}
#endif
