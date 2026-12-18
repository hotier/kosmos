#if DEBUG
import Foundation
import Observation
import SwiftUI
import UIKit

@Observable
@MainActor
final class DebugBridgeRuntime {
    static let shared = DebugBridgeRuntime()

    private(set) var isEnabled = false
    private(set) var isListening = false
    private(set) var endpoint: DebugBridgeEndpoint?
    private(set) var lastError: String?
    private(set) var currentPage = "首页"
    private(set) var scenePhaseLabel = "active"
    private(set) var lastMemoryWarningAt: Date?

    @ObservationIgnored weak var store: Store?
    @ObservationIgnored weak var assistantChat: AssistantChatModel?
    @ObservationIgnored private var server: DebugBridgeServer?
    @ObservationIgnored private var pageStack: [String] = []
    @ObservationIgnored private var rootPage = "首页"
    @ObservationIgnored private var screenCache: Data?
    @ObservationIgnored private var screenCacheTime: Date?
    @ObservationIgnored private var idleTimerOverridden = false
    @ObservationIgnored private var savedIdleTimerDisabled = false
    @ObservationIgnored private var lastEventSignature: UInt64 = 0
    @ObservationIgnored private var eventVersion: UInt64 = 0
    @ObservationIgnored private var sessionToken: String?

    private init() {}

    func attach(store: Store, assistantChat: AssistantChatModel) {
        self.store = store
        self.assistantChat = assistantChat
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        lastError = nil
        if enabled {
            sessionToken = nil
            if scenePhaseLabel == "active" {
                startServer()
            }
        } else {
            stopServer()
            endpoint = nil
            sessionToken = nil
        }
    }

    func updateScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            scenePhaseLabel = "active"
            if isEnabled {
                startServer()
            } else {
                updateIdleTimer(disabled: false)
            }
        case .inactive:
            scenePhaseLabel = "inactive"
            updateIdleTimer(disabled: false)
        case .background:
            scenePhaseLabel = "background"
            updateIdleTimer(disabled: false)
            stopServer()
            endpoint = nil
        @unknown default:
            scenePhaseLabel = "unknown"
            updateIdleTimer(disabled: false)
        }
    }

    func noteMemoryWarning() {
        lastMemoryWarningAt = Date()
        screenCache = nil
        screenCacheTime = nil
    }

    func setRootPage(_ page: String) {
        rootPage = page
        currentPage = pageStack.last ?? page
        clearScreenCache()
    }

    func pushPage(_ page: String) {
        if pageStack.last != page {
            pageStack.append(page)
        }
        currentPage = pageStack.last ?? rootPage
        clearScreenCache()
    }

    func popPage(_ page: String? = nil) {
        if let page {
            guard let index = pageStack.lastIndex(of: page) else { return }
            pageStack.remove(at: index)
        } else {
            guard !pageStack.isEmpty else { return }
            pageStack.removeLast()
        }
        currentPage = pageStack.last ?? rootPage
        clearScreenCache()
    }

    private func clearScreenCache() {
        screenCache = nil
        screenCacheTime = nil
    }

    // MARK: - Server lifecycle

    private func startServer() {
        guard isEnabled, !isListening else { return }
        guard let store else {
            lastError = "账本状态尚未接入调试桥。"
            return
        }

        let handlers = makeHandlers(store: store)
        let server = DebugBridgeServer(handlers: handlers)
        do {
            let endpoint = try server.start(token: sessionToken)
            self.server = server
            self.endpoint = endpoint
            self.sessionToken = endpoint.token
            self.isListening = true
            self.lastError = nil
            self.lastEventSignature = 0
            self.eventVersion = 0
            updateIdleTimer(disabled: true)
            diagLog(
                "DebugBridge",
                "只读调试桥已启动：127.0.0.1:\(endpoint.port)",
                category: .app
            )
        } catch {
            self.server = nil
            self.endpoint = nil
            self.isListening = false
            self.lastError = error.localizedDescription
            updateIdleTimer(disabled: false)
            diagLog(
                "DebugBridge",
                "启动失败：\(error.localizedDescription)",
                category: .error,
                level: .error
            )
        }
    }

    private func stopServer() {
        guard let server else {
            isListening = false
            updateIdleTimer(disabled: false)
            return
        }
        server.stop()
        self.server = nil
        isListening = false
        updateIdleTimer(disabled: false)
        diagLog("DebugBridge", "只读调试桥已停止", category: .app)
    }

    private func updateIdleTimer(disabled: Bool) {
        if disabled {
            guard !idleTimerOverridden else { return }
            savedIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            idleTimerOverridden = true
        } else {
            guard idleTimerOverridden else { return }
            UIApplication.shared.isIdleTimerDisabled = savedIdleTimerDisabled
            idleTimerOverridden = false
        }
    }

    private func makeHandlers(store: Store) -> DebugBridgeHandlers {
        DebugBridgeHandlers(
            home: { [weak self] in
                guard self != nil else {
                    return .text("调试桥已停止", statusCode: 503)
                }
                return .html(DebugBridgePanelHTML.document())
            },
            health: { [weak self] in
                .json(
                    DebugBridgeHealthPayload(
                        ok: self?.isListening == true,
                        service: "MoneyNoteDebugBridge",
                        version: 1,
                        generatedAtMilliseconds: Self.nowMilliseconds()
                    )
                )
            },
            state: { [weak self] in
                guard let self else {
                    return .json(["error": "bridge_stopped"], statusCode: 503)
                }
                return .json(self.makeStatePayload(store: store))
            },
            logs: { [weak self] since, includeRaw in
                guard let self else {
                    return .json(["error": "bridge_stopped"], statusCode: 503)
                }
                return .json(
                    self.makeLogsPayload(
                        store: store,
                        sinceMilliseconds: since,
                        includeRaw: includeRaw
                    )
                )
            },
            telemetry: { [weak self] includeRaw in
                guard let self else {
                    return .json(["error": "bridge_stopped"], statusCode: 503)
                }
                let snapshot = DebugAITraceStore.shared.snapshot(
                    redaction: DebugAITraceRedaction(
                        sensitiveValues: self.sensitiveValues(store: store),
                        includeRawContent: includeRaw
                    )
                )
                return .json(snapshot)
            },
            screenJPEG: { [weak self] in
                guard let self else {
                    return .json(["error": "bridge_stopped"], statusCode: 503)
                }
                return await self.makeScreenResponse()
            },
            event: { [weak self] sinceVersion in
                self?.makeEvent(sinceVersion: sinceVersion)
            }
        )
    }

    // MARK: - State

    private func makeStatePayload(store: Store) -> DebugBridgeStatePayload {
        let aiSettings = store.settings.ai
        let selectedModel = aiSettings.selectedModelId.flatMap(ModelCatalog.model)
        let loadedModel = loadedOfflineModel()
        let chats = assistantChat
        let recent = recentTransactions(in: store)

        return DebugBridgeStatePayload(
            schemaVersion: 1,
            generatedAtMilliseconds: Self.nowMilliseconds(),
            revision: store.revision,
            currentPage: currentPage,
            scenePhase: scenePhaseLabel,
            bridge: DebugBridgeConnectionPayload(
                enabled: isEnabled,
                listening: isListening,
                port: endpoint?.port,
                lastError: lastError.map { redact($0, store: store) },
                lastMemoryWarningAtMilliseconds: lastMemoryWarningAt.map(Self.milliseconds)
            ),
            app: appPayload(),
            ledger: DebugBridgeLedgerPayload(
                transactionCount: store.transactions.count,
                categoryCount: store.categories.count,
                accountCount: store.accounts.count,
                bookCount: store.books.count,
                budgetCount: store.budgets.count,
                recurringRuleCount: store.recurringRules.count,
                savingsGoalCount: store.savingsGoals.count,
                hasUnsavedChanges: store.hasUnsavedChanges,
                persistenceIssue: store.persistenceIssue.map {
                    redact($0.message, store: store)
                },
                currentBook: bookPayload(store.currentBook, transactions: store.transactions),
                books: store.books.map {
                    bookPayload($0, transactions: store.transactions)
                },
                recentTransactions: recent.transactions,
                transactionsTruncated: recent.truncated
            ),
            ai: DebugBridgeAIPayload(
                selectedModelID: selectedModel?.id,
                selectedModelName: selectedModel?.displayName,
                loadedModelID: loadedModel?.id,
                loadedModelName: loadedModel?.displayName,
                assistantRunning: chats?.isRunning ?? false,
                assistantCommitting: chats?.isCommitting ?? false,
                thinkingMode: chats?.thinkingEnabled ?? false,
                pendingImageCount: chats?.pendingImages.count ?? 0,
                pendingConfirmation: chats?.pendingConfirmation != nil,
                messageCount: chats?.messages.count ?? 0,
                currentTaskID: chats?.currentTask?.id,
                currentTaskStatus: chats?.currentTask?.status.rawValue,
                traceRevision: DebugAITraceStore.shared.revisionSnapshot(),
                models: ModelCatalog.builtin.map(modelPayload)
            ),
            settings: DebugBridgeSettingsPayload(
                aiMode: aiSettings.mode.rawValue,
                localEngine: aiSettings.localEngine.rawValue,
                selectedModelID: aiSettings.selectedModelId,
                selectedModelName: selectedModel?.displayName,
                cloudModel: aiSettings.cloudModel,
                cloudKeyConfigured: !aiSettings.cloudAPIKey
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                cloudEndpointConfigured: !aiSettings.cloudBaseURL
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                locationEnabled: store.settings.locationEnabled,
                theme: store.settings.theme.rawValue
            )
        )
    }

    private func appPayload() -> DebugBridgeAppPayload {
        let info = Bundle.main.infoDictionary
        return DebugBridgeAppPayload(
            version: info?["CFBundleShortVersionString"] as? String ?? "?",
            build: info?["CFBundleVersion"] as? String ?? "?",
            operatingSystem: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            deviceModel: UIDevice.current.model
        )
    }

    private func bookPayload(
        _ book: Book,
        transactions: [Transaction]
    ) -> DebugBridgeBookPayload {
        let scoped = transactions.filter { $0.bookId == book.id }
        var income = 0
        var expense = 0
        var transfer = 0
        for transaction in scoped {
            switch transaction.type {
            case .income:
                if !transaction.excludeFromIncome {
                    income += abs(transaction.amountCents)
                }
            case .expense:
                if !transaction.excludeFromIncome {
                    expense += abs(transaction.amountCents)
                }
            case .transfer:
                transfer += abs(transaction.amountCents)
            }
        }
        return DebugBridgeBookPayload(
            id: book.id,
            name: book.name,
            currency: book.currency,
            transactionCount: scoped.count,
            incomeCents: income,
            expenseCents: expense,
            transferCents: transfer
        )
    }

    private func recentTransactions(
        in store: Store
    ) -> (transactions: [DebugBridgeTransactionPayload], truncated: Bool) {
        let limit = 80
        let currentBookID = store.currentBookId
        let ordered = store.transactions
            .filter { $0.bookId == currentBookID }
            .sorted { lhs, rhs in
                if lhs.date != rhs.date {
                    return lhs.date > rhs.date
                }
                return lhs.createdAt > rhs.createdAt
            }
        let categoryNames = Dictionary(
            uniqueKeysWithValues: store.categories.map { ($0.id, $0.name) }
        )
        let accountNames = Dictionary(
            uniqueKeysWithValues: store.accounts.map { ($0.id, $0.name) }
        )
        let payload = ordered.prefix(limit).map { transaction in
            let sensitiveValues = sensitiveValues(store: store)
            return DebugBridgeTransactionPayload(
                id: transaction.id,
                bookId: transaction.bookId,
                type: transaction.type.rawValue,
                amountCents: transaction.amountCents,
                categoryId: transaction.categoryId,
                categoryName: categoryNames[transaction.categoryId],
                accountId: transaction.accountId,
                accountName: transaction.accountId.flatMap { accountNames[$0] },
                merchant: DebugAITraceRedactor.redact(
                    transaction.merchant,
                    sensitiveValues: sensitiveValues
                ),
                productName: transaction.productName.map {
                    DebugAITraceRedactor.redact($0, sensitiveValues: sensitiveValues)
                },
                note: transaction.note.map {
                    DebugAITraceRedactor.redact($0, sensitiveValues: sensitiveValues)
                },
                date: transaction.date,
                tags: transaction.tags.map {
                    DebugAITraceRedactor.redact($0, sensitiveValues: sensitiveValues)
                },
                createdAt: transaction.createdAt,
                location: transaction.location.map {
                    DebugAITraceRedactor.redact($0, sensitiveValues: sensitiveValues)
                },
                discountCents: transaction.discountCents,
                refundCents: transaction.refundCents,
                isReimbursable: transaction.isReimbursable,
                hasReceipt: transaction.receiptUri != nil
            )
        }
        return (Array(payload), ordered.count > limit)
    }

    private func loadedOfflineModel() -> ModelDescriptor? {
        guard let loadedPath = LlamaBridge.shared.loadedModelPathSnapshot() else {
            return nil
        }
        return ModelCatalog.builtin.first { model in
            model.files.contains { file in
                ModelCatalog.localDirectory(for: model)
                    .appendingPathComponent(file.name)
                    .path == loadedPath
            }
        }
    }

    private func modelPayload(_ model: ModelDescriptor) -> DebugBridgeModelPayload {
        let manager = ModelDownloadManager.shared
        let status = manager.status[model.id]
        return DebugBridgeModelPayload(
            id: model.id,
            name: model.displayName,
            capability: model.capability.rawValue,
            ready: manager.isReady(model),
            status: Self.modelStatusName(status),
            progress: manager.progress[model.id],
            downloadQueuePosition: manager.queuePosition(for: model.id),
            downloadedBytes: manager.diskUsage(model),
            totalBytes: model.totalBytes
        )
    }

    private static func modelStatusName(
        _ status: ModelDownloadManager.DownloadStatus?
    ) -> String {
        switch status {
        case .notDownloaded, .none:
            return "not_downloaded"
        case .queued:
            return "queued"
        case .downloading:
            return "downloading"
        case .pausing:
            return "pausing"
        case .paused:
            return "paused"
        case .verifying:
            return "verifying"
        case .ready:
            return "ready"
        case .failed:
            return "failed"
        }
    }

    // MARK: - Logs and telemetry

    private func makeLogsPayload(
        store: Store,
        sinceMilliseconds: Int64?,
        includeRaw: Bool
    ) -> DebugBridgeLogsPayload {
        let snapshot = DiagnosticLog.shared.entrySnapshot()
        let filtered: [DiagnosticLog.Entry]
        if let sinceMilliseconds {
            filtered = Array(
                snapshot
                    .filter { Self.milliseconds($0.time) > sinceMilliseconds }
                    .prefix(500)
                    .reversed()
            )
        } else {
            filtered = Array(snapshot.prefix(200).reversed())
        }

        let sensitiveValues = sensitiveValues(store: store)
        let maximumCharacters = includeRaw ? 12_000 : 720
        var truncated = false
        var latestMilliseconds = sinceMilliseconds ?? 0
        let entries = filtered.map { entry in
            let time = Self.milliseconds(entry.time)
            latestMilliseconds = max(latestMilliseconds, time)
            var message = DebugAITraceRedactor.redact(
                entry.message,
                sensitiveValues: sensitiveValues
            )
            if message.count > maximumCharacters {
                let omitted = message.count - maximumCharacters
                message = String(message.prefix(maximumCharacters))
                    + "\n…[已截断 \(omitted) 字]"
                truncated = true
            }
            return DebugBridgeLogEntryPayload(
                id: entry.id.uuidString,
                timeMilliseconds: time,
                category: entry.category.rawValue,
                level: entry.level.rawValue,
                tag: entry.tag,
                message: message
            )
        }
        return DebugBridgeLogsPayload(
            generatedAtMilliseconds: Self.nowMilliseconds(),
            cursorMilliseconds: latestMilliseconds,
            entries: entries,
            truncatedMessages: truncated
        )
    }

    // MARK: - Screenshot

    private func makeScreenResponse() async -> DebugBridgeHTTPResponse {
        guard scenePhaseLabel == "active" else {
            return .json(
                ["error": "screen_unavailable_while_inactive"],
                statusCode: 503
            )
        }
        if let screenCache,
           let screenCacheTime,
           Date().timeIntervalSince(screenCacheTime) < 1.0 {
            return jpegResponse(screenCache)
        }
        guard let data = captureScreenJPEG() else {
            return .json(["error": "screen_capture_failed"], statusCode: 503)
        }
        screenCache = data
        screenCacheTime = Date()
        return jpegResponse(data)
    }

    private func jpegResponse(_ data: Data) -> DebugBridgeHTTPResponse {
        DebugBridgeHTTPResponse(
            headers: [
                "Content-Type": "image/jpeg",
                "Cache-Control": "no-store",
            ],
            body: data
        )
    }

    private func captureScreenJPEG() -> Data? {
        guard let window = visibleWindow(), window.bounds.width > 0,
              window.bounds.height > 0 else {
            return nil
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(window.screen.scale, 2.0)
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        let image = renderer.image { _ in
            window.drawHierarchy(
                in: window.bounds,
                afterScreenUpdates: false
            )
        }
        return image.jpegData(compressionQuality: 0.76)
    }

    private func visibleWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { !$0.isHidden && $0.alpha > 0.01 }
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    // MARK: - Event stream

    private func makeEvent(sinceVersion: UInt64) -> DebugBridgeEvent? {
        let signature = currentEventSignature()
        if signature != lastEventSignature {
            lastEventSignature = signature
            eventVersion &+= 1
        }
        guard eventVersion > sinceVersion else { return nil }
        let payload = DebugBridgeEventPayload(
            version: eventVersion,
            revision: store?.revision ?? 0,
            traceRevision: DebugAITraceStore.shared.revisionSnapshot(),
            logCursorMilliseconds: DiagnosticLog.shared.entrySnapshot().first
                .map { Self.milliseconds($0.time) } ?? 0,
            currentPage: currentPage,
            generatedAtMilliseconds: Self.nowMilliseconds()
        )
        guard let data = try? JSONEncoder().encode(payload) else { return nil }
        return DebugBridgeEvent(version: eventVersion, data: data)
    }

    private func currentEventSignature() -> UInt64 {
        var hasher = Hasher()
        hasher.combine(store?.revision ?? 0)
        hasher.combine(DiagnosticLog.shared.entrySnapshot().first?.time.timeIntervalSince1970 ?? 0)
        hasher.combine(DebugAITraceStore.shared.revisionSnapshot())
        hasher.combine(currentPage)
        hasher.combine(scenePhaseLabel)
        hasher.combine(assistantChat?.isRunning ?? false)
        hasher.combine(assistantChat?.isCommitting ?? false)
        hasher.combine(assistantChat?.messages.count ?? 0)
        hasher.combine(store?.hasUnsavedChanges ?? false)
        hasher.combine(store?.persistenceIssue != nil)
        return UInt64(truncatingIfNeeded: hasher.finalize())
    }

    // MARK: - Privacy

    private func sensitiveValues(store: Store) -> [String] {
        var values = [
            store.settings.ai.cloudAPIKey,
            store.settings.ai.cloudBaseURL,
            NSHomeDirectory(),
            NSUserName(),
            ProcessInfo.processInfo.hostName,
            endpoint?.token ?? "",
        ]
        for key in ["HOME", "USER", "USERNAME", "LOGNAME", "USERPROFILE"] {
            if let value = ProcessInfo.processInfo.environment[key] {
                values.append(value)
            }
        }
        return values.filter { $0.count >= 3 }
    }

    private func redact(_ value: String, store: Store) -> String {
        DebugAITraceRedactor.redact(
            value,
            sensitiveValues: sensitiveValues(store: store)
        )
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }

    private static func nowMilliseconds() -> Int64 {
        milliseconds(Date())
    }
}
#endif
