import Foundation

@MainActor
enum QuickAddInboxSelfTest {
    struct Result: CustomStringConvertible {
        var passed = 0
        var failed = 0
        var details: [String] = []

        var succeeded: Bool { failed == 0 }

        mutating func check(_ condition: Bool, _ name: String) {
            if condition {
                passed += 1
            } else {
                failed += 1
                details.append("FAIL: \(name)")
            }
        }

        mutating func fail(_ name: String) {
            check(false, name)
        }

        var description: String {
            "QuickAdd inbox self-test: \(passed) passed, \(failed) failed"
                + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
        }
    }

    static func run() async -> Result {
        var result = Result()
        do {
            try checkStoreLifecycle(&result)
        } catch {
            result.fail("store lifecycle threw: \(error)")
        }
        do {
            try checkCorruptInboxPreserved(&result)
        } catch {
            result.fail("corrupt inbox test threw: \(error)")
        }
        do {
            try checkCrossProcessLocking(&result)
        } catch {
            result.fail("cross-process locking test threw: \(error)")
        }
        do {
            try await checkNeedsReviewCommitReplayUndo(&result)
        } catch {
            result.fail("review/commit/undo test threw: \(error)")
        }
        do {
            try await checkRejectedFailureRetry(&result)
        } catch {
            result.fail("failure retry test threw: \(error)")
        }
        do {
            try await checkConflictAndForkResolution(&result)
        } catch {
            result.fail("conflict fork test threw: \(error)")
        }
        do {
            try await checkReplayAfterCrashWindow(&result)
        } catch {
            result.fail("crash replay test threw: \(error)")
        }
        do {
            try await checkUndoConflictTracking(&result)
        } catch {
            result.fail("undo conflict test threw: \(error)")
        }
        return result
    }

    private static func checkStoreLifecycle(_ result: inout Result) throws {
        let directory = try InboxTestFixtures.temporaryDirectory("store")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = QuickAddInboxStore(
            fileURL: directory.appendingPathComponent("inbox.json")
        )
        let now = InboxTestFixtures.now
        let request = makeRequest(
            id: "quickadd_store_lifecycle",
            note: "午饭",
            amountText: "25.50",
            now: now
        )

        let first = try store.enqueue(request, now: now)
        result.check(first.inserted, "first enqueue inserts a request")
        result.check(first.record.status == .pendingReview, "new request starts as pendingReview")
        result.check(first.record.revision == 0, "new request starts at revision zero")
        result.check(first.record.attempts == 0, "new request starts with zero attempts")
        result.check(first.record.request.id.hasPrefix("quickadd_"), "request carries a stable id")
        result.check(
            first.record.idempotencyKey == "quickadd:quickadd_store_lifecycle",
            "request carries a stable idempotency key"
        )

        let duplicate = try store.enqueue(request, now: now.addingTimeInterval(3))
        result.check(!duplicate.inserted, "same request is idempotently enqueued once")
        result.check(duplicate.record == first.record, "duplicate enqueue leaves stored record unchanged")

        switch store.loadState() {
        case .loaded(let records):
            result.check(records.count == 1, "enqueued request persists to disk")
            result.check(records.first == first.record, "reloaded record matches enqueued record")
        case .corrupted:
            result.fail("fresh inbox loads as valid")
        }

        let changedRequest = QuickAddInboxRequest(
            id: request.id,
            idempotencyKey: request.idempotencyKey,
            createdAt: request.createdAt,
            origin: request.origin,
            note: "不同内容",
            amountText: request.amountText,
            type: request.type
        )
        do {
            _ = try store.enqueue(changedRequest, now: now)
            result.fail("reusing request id with different content throws")
        } catch let error as QuickAddInboxStoreError {
            result.check(
                error == .requestIdentityConflict(id: request.id),
                "request identity conflict is reported"
            )
        }

        let duplicateKeyRequest = QuickAddInboxRequest(
            id: "quickadd_other",
            idempotencyKey: request.idempotencyKey,
            createdAt: request.createdAt,
            origin: request.origin,
            note: request.note,
            amountText: request.amountText,
            type: request.type
        )
        do {
            _ = try store.enqueue(duplicateKeyRequest, now: now)
            result.fail("duplicate idempotency key across ids throws")
        } catch let error as QuickAddInboxStoreError {
            result.check(
                error == .duplicateIdempotencyKey(request.idempotencyKey),
                "duplicate idempotency key is rejected"
            )
        }

        let partialInput = ExplicitEntryInput(amountCents: 2_550)
        let claimTime = now.addingTimeInterval(10)
        let claim = try store.claim(
            id: request.id,
            expectedRevision: 0,
            explicitInput: partialInput,
            now: claimTime
        )
        guard case .claimed(let processing, let token1) = claim else {
            result.fail("first claim succeeds")
            return
        }
        result.check(processing.status == .processing, "claim marks request processing")
        result.check(processing.attempts == 1, "claim increments attempts")
        result.check(processing.revision == 1, "claim increments revision")
        result.check(processing.explicitInput == partialInput, "claim stores explicit input")
        result.check(processing.processingToken == token1, "claim returns matching processing token")

        let busy = try store.claim(
            id: request.id,
            expectedRevision: 0,
            explicitInput: ExplicitEntryInput(),
            now: claimTime.addingTimeInterval(1)
        )
        if case .busy(let busyRecord) = busy {
            result.check(
                busyRecord.attempts == 1 && busyRecord.processingToken == token1,
                "active processing rejects concurrent claim as busy"
            )
        } else {
            result.fail("active processing claim returns busy")
        }

        let takeoverTime = claimTime.addingTimeInterval(121)
        let staleTakeover = try store.claim(
            id: request.id,
            expectedRevision: 0,
            explicitInput: partialInput,
            now: takeoverTime
        )
        if case .stale = staleTakeover {
            result.check(true, "expired lease still enforces expected revision")
        } else {
            result.fail("expired lease enforces expected revision")
        }

        let takeover = try store.claim(
            id: request.id,
            expectedRevision: processing.revision,
            explicitInput: partialInput,
            now: takeoverTime
        )
        guard case .claimed(let reclaimed, let token2) = takeover else {
            result.fail("expired processing lease can be reclaimed")
            return
        }
        result.check(token2 != token1, "reclaim issues a fresh processing token")
        result.check(reclaimed.attempts == 2, "reclaim records another attempt")
        result.check(reclaimed.revision == processing.revision + 1, "reclaim advances revision")

        let staleFinish = try store.finish(
            id: request.id,
            claimToken: token1,
            completion: .pendingReview(reasons: ["旧令牌"], warnings: []),
            now: takeoverTime.addingTimeInterval(1)
        )
        if case .stale = staleFinish {
            result.check(true, "old processing token cannot finish reclaimed request")
        } else {
            result.fail("old processing token is rejected")
        }

        let finished = try store.finish(
            id: request.id,
            claimToken: token2,
            completion: .pendingReview(
                reasons: ["请选择账户。"],
                warnings: ["已使用当前时间。"]
            ),
            now: takeoverTime.addingTimeInterval(1)
        )
        guard case .updated(let reviewed) = finished else {
            result.fail("active token finishes request")
            return
        }
        result.check(reviewed.status == .pendingReview, "pending review status persists")
        result.check(reviewed.reasons == ["请选择账户。"], "review reasons persist")
        result.check(reviewed.warnings == ["已使用当前时间。"], "review warnings persist")
        result.check(reviewed.processingToken == nil, "finish clears processing token")
        result.check(reviewed.receipt == nil, "pending review has no receipt")

        let replacement = try store.forkAsNew(
            from: request.id,
            explicitInput: InboxTestFixtures.validExpenseInput(),
            now: now.addingTimeInterval(200)
        )
        result.check(replacement.id != request.id, "fork creates a new request id")
        result.check(
            replacement.idempotencyKey != request.idempotencyKey,
            "fork creates a new idempotency key"
        )
        result.check(replacement.forkedFrom == request.id, "fork records source request")
        result.check(replacement.status == .pendingReview, "forked request starts pendingReview")
        result.check(
            replacement.explicitInput == InboxTestFixtures.validExpenseInput(),
            "fork preserves explicit fields"
        )
        result.check(
            replacement.request.note == request.note
                && replacement.request.amountText == request.amountText
                && replacement.request.origin == request.origin,
            "fork preserves raw request payload"
        )

        let superseded = try store.record(id: request.id)
        result.check(superseded?.status == .superseded, "fork supersedes original request")
        result.check(
            superseded?.supersededBy == replacement.id,
            "superseded request points to replacement"
        )
        switch store.loadState() {
        case .loaded(let records):
            result.check(records.count == 2, "fork persists both source and replacement")
        case .corrupted:
            result.fail("forked inbox remains valid")
        }

        let fractionalURL = directory.appendingPathComponent("fractional.json")
        let fractionalStore = QuickAddInboxStore(fileURL: fractionalURL)
        let fractionalDate = Date(timeIntervalSince1970: 1_797_336_000.123_456_7)
        let fractionalRequest = QuickAddInboxRequest(
            id: "quickadd_fractional_time",
            idempotencyKey: "quickadd:quickadd_fractional_time",
            createdAt: fractionalDate,
            origin: .appIntent,
            note: "小数秒",
            amountText: "9.90",
            type: .expense
        )
        let fractionalFirst = try fractionalStore.enqueue(
            fractionalRequest,
            now: fractionalDate
        )
        let fractionalSecond = try fractionalStore.enqueue(
            fractionalRequest,
            now: fractionalDate.addingTimeInterval(1)
        )
        result.check(
            fractionalFirst.inserted && !fractionalSecond.inserted,
            "same request with fractional timestamp remains idempotent after disk round-trip"
        )

        let historyURL = directory.appendingPathComponent("history.json")
        let historyStore = QuickAddInboxStore(fileURL: historyURL, maxTerminalHistory: 2)
        let firstHistory = try historyStore.enqueue(
            makeRequest(
                id: "quickadd_history_0",
                note: "历史",
                amountText: "1.00",
                now: now
            ),
            now: now
        ).record
        let secondHistory = try historyStore.forkAsNew(
            from: firstHistory.id,
            explicitInput: ExplicitEntryInput(amountCents: 100),
            now: now.addingTimeInterval(1)
        )
        let thirdHistory = try historyStore.forkAsNew(
            from: secondHistory.id,
            explicitInput: ExplicitEntryInput(amountCents: 200),
            now: now.addingTimeInterval(2)
        )
        let fourthHistory = try historyStore.forkAsNew(
            from: thirdHistory.id,
            explicitInput: ExplicitEntryInput(amountCents: 300),
            now: now.addingTimeInterval(3)
        )
        switch historyStore.loadState() {
        case .loaded(let records):
            let ids = Set(records.map(\.id))
            result.check(ids.contains(fourthHistory.id), "terminal history keeps newest open request")
            result.check(ids.contains(thirdHistory.id), "terminal history keeps newer superseded record")
            result.check(ids.contains(secondHistory.id), "terminal history keeps second newest superseded record")
            result.check(!ids.contains(firstHistory.id), "terminal history trims oldest terminal record")
            result.check(records.count == 3, "terminal history cap retains open plus two terminal records")
        case .corrupted:
            result.fail("trimmed history remains valid")
        }
    }

    private static func checkCorruptInboxPreserved(_ result: inout Result) throws {
        let directory = try InboxTestFixtures.temporaryDirectory("corrupt")
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURL = directory.appendingPathComponent("inbox.json")
        let bytes = Data("{\"schemaVersion\":1,\"records\":[".utf8)
        try bytes.write(to: fileURL)
        let store = QuickAddInboxStore(fileURL: fileURL)

        switch store.loadState() {
        case .corrupted(let path, let detail):
            result.check(path == fileURL.path, "corrupt state reports inbox path")
            result.check(!detail.isEmpty, "corrupt state reports diagnostic detail")
        case .loaded:
            result.fail("malformed JSON is reported as corrupted")
        }
        result.check(
            try Data(contentsOf: fileURL) == bytes,
            "reading malformed JSON does not modify original bytes"
        )

        do {
            _ = try store.enqueue(
                makeRequest(
                    id: "quickadd_corrupt_write",
                    note: "不应覆盖",
                    amountText: "10.00",
                    now: InboxTestFixtures.now
                ),
                now: InboxTestFixtures.now
            )
            result.fail("mutation against corrupt inbox throws")
        } catch {
            result.check(true, "mutation against corrupt inbox throws")
        }
        result.check(
            try Data(contentsOf: fileURL) == bytes,
            "failed mutation never overwrites corrupt inbox"
        )

        let schemaBytes = Data("{\"schemaVersion\":99,\"records\":[]}".utf8)
        try schemaBytes.write(to: fileURL)
        switch store.loadState() {
        case .corrupted:
            result.check(true, "unsupported schema version is rejected")
        case .loaded:
            result.fail("unsupported schema version is rejected")
        }
        do {
            _ = try store.record(id: "anything")
            result.fail("typed read on unsupported schema throws")
        } catch {
            result.check(true, "typed read on unsupported schema throws")
        }
        result.check(
            try Data(contentsOf: fileURL) == schemaBytes,
            "unsupported schema bytes remain untouched"
        )
    }

    private static func checkCrossProcessLocking(_ result: inout Result) throws {
        let directory = try InboxTestFixtures.temporaryDirectory("cross-process")
        defer { try? FileManager.default.removeItem(at: directory) }

        let claimURL = directory.appendingPathComponent("claim-inbox.json")
        let claimStore = QuickAddInboxStore(fileURL: claimURL)
        let now = InboxTestFixtures.now
        let request = makeRequest(
            id: "quickadd_cross_process_claim",
            note: "并发领取",
            amountText: "66.00",
            now: now
        )
        _ = try claimStore.enqueue(request, now: now)

        let claimBarrier = directory.appendingPathComponent("claim.go")
        let claimArguments = (0..<3).map { _ in
            [
                "--child-claim",
                claimURL.path,
                request.id,
                "0",
                String(now.timeIntervalSince1970),
                claimBarrier.path,
            ]
        }
        let claimChildren = try runChildren(
            claimArguments,
            executable: URL(fileURLWithPath: CommandLine.arguments[0]),
            barrierURL: claimBarrier
        )
        let claimOutputs = claimChildren.map(\.output)
        result.check(
            claimChildren.allSatisfy { $0.status == 0 },
            "all concurrent claim children exit cleanly"
        )
        let claimedLines = claimOutputs.filter { $0.hasPrefix("claimed ") }
        let busyLines = claimOutputs.filter { $0.hasPrefix("busy ") }
        result.check(claimedLines.count == 1, "exactly one child claims the request")
        result.check(busyLines.count == 2, "other concurrent children observe busy processing")

        let persisted = try claimStore.record(id: request.id)
        result.check(persisted?.status == .processing, "claimed request is persisted as processing")
        result.check(persisted?.attempts == 1, "concurrent claims increment attempts once")
        if let claimedLine = claimedLines.first {
            let parts = claimedLine.split(separator: " ")
            if parts.count >= 2 {
                result.check(
                    persisted?.processingToken == String(parts[1]),
                    "persisted token matches the sole successful child"
                )
            } else {
                result.fail("claimed child output includes token")
            }
        }

        let enqueueURL = directory.appendingPathComponent("enqueue-inbox.json")
        let enqueueBarrier = directory.appendingPathComponent("enqueue.go")
        let enqueueArguments = (0..<4).map { index in
            [
                "--child-enqueue",
                enqueueURL.path,
                "quickadd_child_\(index)",
                String(now.timeIntervalSince1970),
                enqueueBarrier.path,
            ]
        }
        let enqueueChildren = try runChildren(
            enqueueArguments,
            executable: URL(fileURLWithPath: CommandLine.arguments[0]),
            barrierURL: enqueueBarrier
        )
        result.check(
            enqueueChildren.allSatisfy { $0.status == 0 && $0.output.hasPrefix("inserted ") },
            "all concurrent enqueue children insert once"
        )
        let enqueueStore = QuickAddInboxStore(fileURL: enqueueURL)
        switch enqueueStore.loadState() {
        case .loaded(let records):
            let ids = Set(records.map(\.id))
            result.check(records.count == 4, "concurrent enqueue does not lose records")
            result.check(
                ids == Set((0..<4).map { "quickadd_child_\($0)" }),
                "all concurrently inserted request ids are present"
            )
        case .corrupted:
            result.fail("concurrent enqueue produces a valid inbox")
        }
    }

    private static func checkNeedsReviewCommitReplayUndo(_ result: inout Result) async throws {
        let directory = try InboxTestFixtures.temporaryDirectory("review-flow")
        defer { try? FileManager.default.removeItem(at: directory) }

        let now = InboxTestFixtures.now
        let ledger = InboxTestLedger()
        let inbox = QuickAddInboxStore(
            fileURL: directory.appendingPathComponent("inbox.json")
        )
        let coordinator = EntryCoordinator(
            store: ledger,
            journalURL: directory.appendingPathComponent("journal.json")
        )
        let processor = QuickAddInboxProcessor(
            ledger: ledger,
            inbox: inbox,
            coordinator: coordinator
        )

        let first = try await processor.submitNew(
            note: "午饭 美团",
            amountText: "35.50",
            type: .expense,
            origin: .inApp,
            now: now
        )
        guard case .pendingReview(let pending) = first else {
            result.fail("missing account enters pendingReview")
            return
        }
        result.check(pending.status == .pendingReview, "processor persists pendingReview")
        result.check(pending.attempts == 1, "initial review attempt is tracked")
        result.check(pending.lastAttemptAt == now, "last attempt timestamp is tracked")
        result.check(pending.reasons.contains { $0.contains("账户") }, "missing account reason persists")
        result.check(!pending.warnings.isEmpty, "autofill warnings persist for review")
        result.check(pending.receipt == nil, "pending review has no receipt")
        result.check(ledger.transactions.isEmpty, "pending review writes no transaction")

        let input = InboxTestFixtures.validExpenseInput(
            amountCents: 3_550,
            merchant: "午饭 美团",
            note: "午饭 美团"
        )
        let completedResult = try await processor.forkAndProcess(
            recordID: pending.id,
            explicitInput: input,
            now: now.addingTimeInterval(5)
        )
        guard case .completed(let committed, let replayed) = completedResult else {
            result.fail("reviewed completion commits transaction")
            return
        }
        result.check(!replayed, "first reviewed completion is not marked replayed")
        result.check(committed.id != pending.id, "edited fields create a new request id")
        result.check(committed.forkedFrom == pending.id, "edited request traces source id")
        result.check(committed.status == .committed, "completed request is committed")
        result.check(committed.postingWasReplay == false, "first commit is recorded as new posting")
        result.check(committed.receipt?.transactionId == ledger.transactions.first?.id, "receipt matches ledger transaction")
        result.check(ledger.transactions.count == 1, "reviewed completion writes exactly one transaction")
        result.check(ledger.transactions.first?.amountCents == 3_550, "reviewed amount is explicit")
        result.check(ledger.transactions.first?.accountId == "acc_alipay", "reviewed account is explicit")
        result.check(ledger.transactions.first?.categoryId == "exp_food", "reviewed category is explicit")

        let oldRecord = try inbox.record(id: pending.id)
        result.check(oldRecord?.status == .superseded, "original request becomes superseded")
        result.check(oldRecord?.supersededBy == committed.id, "original request links to replacement")

        let duplicateResult = try await processor.processExisting(
            recordID: committed.id,
            expectedRevision: committed.revision,
            explicitInput: input,
            now: now.addingTimeInterval(6)
        )
        if case .completed(let duplicateRecord, let duplicateReplayed) = duplicateResult {
            result.check(duplicateReplayed, "duplicate processing on committed record reports replay")
            result.check(
                duplicateRecord.revision == committed.revision,
                "already completed duplicate does not mutate inbox"
            )
        } else {
            result.fail("duplicate processing returns completed replay")
        }
        result.check(ledger.transactions.count == 1, "duplicate processing creates no second transaction")

        let undoResult = try await processor.undo(
            recordID: committed.id,
            now: now.addingTimeInterval(10)
        )
        guard case .undone(let undone) = undoResult else {
            result.fail("undo returns undone record")
            return
        }
        result.check(undone.status == .undone, "undo updates inbox status")
        result.check(undone.receipt?.undoneAt != nil, "undo stores receipt undone timestamp")
        result.check(undone.lastError == nil, "successful undo clears last error")
        result.check(ledger.transactions.isEmpty, "undo removes matching transaction")

        let repeatedUndo = try await processor.undo(
            recordID: committed.id,
            now: now.addingTimeInterval(11)
        )
        if case .undone(let sameUndo) = repeatedUndo {
            result.check(sameUndo.status == undone.status, "repeat undo keeps undone status")
            result.check(sameUndo.revision == undone.revision, "repeat undo does not bump revision")
            result.check(
                sameUndo.receipt?.commitID == undone.receipt?.commitID
                    && sameUndo.receipt?.undoneAt != nil,
                "repeat undo keeps original undo receipt"
            )
        } else {
            result.fail("repeat undo is idempotent")
        }

        let afterUndoReplay = try await processor.processExisting(
            recordID: committed.id,
            expectedRevision: undone.revision,
            explicitInput: input,
            now: now.addingTimeInterval(12)
        )
        if case .completed(let ended, let endedReplayed) = afterUndoReplay {
            result.check(ended.status == .undone, "processing undone request keeps it undone")
            result.check(endedReplayed, "processing undone request reports replay")
        } else {
            result.fail("processing undone request returns completed state")
        }
        result.check(ledger.transactions.isEmpty, "undone request is never auto-restored")
    }

    private static func checkRejectedFailureRetry(_ result: inout Result) async throws {
        let directory = try InboxTestFixtures.temporaryDirectory("failed-retry")
        defer { try? FileManager.default.removeItem(at: directory) }

        let now = InboxTestFixtures.now
        let ledger = InboxTestLedger()
        let inbox = QuickAddInboxStore(
            fileURL: directory.appendingPathComponent("inbox.json")
        )
        let coordinator = EntryCoordinator(
            store: ledger,
            journalURL: directory.appendingPathComponent("journal.json")
        )
        let processor = QuickAddInboxProcessor(
            ledger: ledger,
            inbox: inbox,
            coordinator: coordinator
        )

        let rejected = try processor.recordRejectedNew(
            note: "金额填错",
            amountText: "0",
            type: .expense,
            origin: .appIntent,
            reasons: ["金额无效，请输入大于 0 的金额。"],
            warnings: ["原始输入已保留。"],
            now: now
        )
        guard case .failed(let failed) = rejected else {
            result.fail("invalid AppIntent input is stored as failed request")
            return
        }
        result.check(failed.status == .failed, "rejected preflight input persists as failed")
        result.check(failed.request.origin == .appIntent, "failed preflight keeps AppIntent origin")
        result.check(failed.request.amountText == "0", "failed preflight preserves raw amount")
        result.check(failed.reasons == ["金额无效，请输入大于 0 的金额。"], "failed reason is traceable")
        result.check(failed.warnings == ["原始输入已保留。"], "failed warnings are traceable")
        result.check(failed.lastError?.contains("金额无效") == true, "failed lastError is populated")
        result.check(failed.attempts == 1, "preflight failure records one attempt")
        result.check(ledger.transactions.isEmpty, "preflight failure writes no transaction")

        let retryInput = InboxTestFixtures.validExpenseInput(
            amountCents: 4_200,
            merchant: "金额填错",
            note: "金额填错",
            categoryId: "exp_shopping",
            accountId: "acc_wechat"
        )
        let retried = try await processor.processExisting(
            recordID: failed.id,
            expectedRevision: failed.revision,
            explicitInput: retryInput,
            now: now.addingTimeInterval(5)
        )
        guard case .completed(let retriedRecord, let replayed) = retried else {
            result.fail("failed request can be corrected and retried")
            return
        }
        result.check(!replayed, "retry that commits is not marked replayed")
        result.check(retriedRecord.id == failed.id, "unchanged request shell keeps stable id")
        result.check(
            retriedRecord.idempotencyKey == failed.idempotencyKey,
            "unchanged request shell keeps stable idempotency key"
        )
        result.check(retriedRecord.attempts == 2, "retry increments attempts")
        result.check(retriedRecord.status == .committed, "successful retry commits")
        result.check(retriedRecord.reasons.isEmpty, "successful retry clears old reasons")
        result.check(retriedRecord.lastError == nil, "successful retry clears last error")
        result.check(ledger.transactions.count == 1, "retry writes one transaction")
        result.check(ledger.transactions.first?.amountCents == 4_200, "retry uses corrected amount")
        result.check(ledger.transactions.first?.accountId == "acc_wechat", "retry uses corrected account")

        let flushLedger = InboxTestLedger()
        flushLedger.flushSucceeds = false
        let flushInbox = QuickAddInboxStore(
            fileURL: directory.appendingPathComponent("flush-inbox.json")
        )
        let flushCoordinator = EntryCoordinator(
            store: flushLedger,
            journalURL: directory.appendingPathComponent("flush-journal.json")
        )
        let flushProcessor = QuickAddInboxProcessor(
            ledger: flushLedger,
            inbox: flushInbox,
            coordinator: flushCoordinator
        )
        let flushPendingResult = try await flushProcessor.submitNew(
            note: "磁盘失败",
            amountText: "19.90",
            type: .expense,
            origin: .inApp,
            now: now.addingTimeInterval(10)
        )
        guard case .pendingReview(let flushPending) = flushPendingResult else {
            result.fail("flush failure setup reaches pending review")
            return
        }
        let flushInput = InboxTestFixtures.validExpenseInput(
            amountCents: 1_990,
            merchant: "磁盘失败",
            note: "磁盘失败",
            categoryId: "exp_food",
            accountId: "acc_alipay",
            date: now.addingTimeInterval(10)
        )
        let flushFailedResult = try await flushProcessor.processExisting(
            recordID: flushPending.id,
            expectedRevision: flushPending.revision,
            explicitInput: flushInput,
            now: now.addingTimeInterval(11)
        )
        guard case .failed(let flushFailed) = flushFailedResult else {
            result.fail("ledger flush failure is stored as failed request")
            return
        }
        result.check(flushFailed.status == .failed, "ledger flush failure persists failed status")
        result.check(
            flushFailed.reasons.contains { $0.contains("账本写入磁盘失败") },
            "ledger flush failure reason is traceable"
        )
        result.check(flushFailed.lastError?.contains("账本写入磁盘失败") == true, "flush failure exposes lastError")
        result.check(flushLedger.transactions.isEmpty, "failed flush rolls back transaction")

        flushLedger.flushSucceeds = true
        let flushRetriedResult = try await flushProcessor.processExisting(
            recordID: flushFailed.id,
            expectedRevision: flushFailed.revision,
            explicitInput: flushInput,
            now: now.addingTimeInterval(12)
        )
        guard case .completed(let flushCommitted, let flushReplayed) = flushRetriedResult else {
            result.fail("flush failure can retry with same idempotency key")
            return
        }
        result.check(!flushReplayed, "successful retry after flush failure is a new commit")
        result.check(flushCommitted.status == .committed, "flush retry commits request")
        result.check(flushCommitted.reasons.isEmpty, "flush retry clears failure reasons")
        result.check(flushLedger.transactions.count == 1, "flush retry writes one transaction")
        result.check(flushLedger.transactions.first?.amountCents == 1_990, "flush retry preserves explicit amount")
    }

    private static func checkConflictAndForkResolution(_ result: inout Result) async throws {
        let directory = try InboxTestFixtures.temporaryDirectory("conflict")
        defer { try? FileManager.default.removeItem(at: directory) }

        let now = InboxTestFixtures.now
        let ledger = InboxTestLedger()
        let inbox = QuickAddInboxStore(
            fileURL: directory.appendingPathComponent("inbox.json")
        )
        let coordinator = EntryCoordinator(
            store: ledger,
            journalURL: directory.appendingPathComponent("journal.json")
        )
        let processor = QuickAddInboxProcessor(
            ledger: ledger,
            inbox: inbox,
            coordinator: coordinator
        )

        let request = makeRequest(
            id: "quickadd_conflict_case",
            note: "原提交",
            amountText: "88.00",
            now: now
        )
        _ = try inbox.enqueue(request, now: now)
        let originalInput = InboxTestFixtures.validExpenseInput(
            amountCents: 8_800,
            merchant: "原提交",
            note: "原提交",
            categoryId: "exp_food",
            accountId: "acc_cash"
        )
        let preCommit = await coordinator.submitQuickAdd(
            note: request.note,
            amountText: request.amountText,
            type: request.type,
            explicitInput: originalInput,
            idempotencyKey: request.idempotencyKey,
            reviewed: false,
            now: now
        )
        guard case .posted(_, let preReplayed) = preCommit else {
            result.fail("test setup commits original journal content")
            return
        }
        result.check(!preReplayed, "conflict setup commits original content once")
        result.check(ledger.transactions.count == 1, "conflict setup writes one transaction")

        let conflictingInput = InboxTestFixtures.validExpenseInput(
            amountCents: 9_900,
            merchant: "修改后",
            note: "修改后",
            categoryId: "exp_shopping",
            accountId: "acc_card"
        )
        let conflictResult = try await processor.processExisting(
            recordID: request.id,
            expectedRevision: 0,
            explicitInput: conflictingInput,
            now: now.addingTimeInterval(1)
        )
        guard case .conflict(let conflictRecord) = conflictResult else {
            result.fail("idempotency key reuse reports conflict")
            return
        }
        result.check(conflictRecord.status == .conflict, "conflict status persists")
        result.check(
            conflictRecord.reasons.contains { $0.contains("幂等键") },
            "conflict records key reuse reason"
        )
        result.check(conflictRecord.lastError?.contains("幂等键") == true, "conflict exposes last error")
        result.check(conflictRecord.receipt == nil, "conflict has no receipt")
        result.check(ledger.transactions.count == 1, "conflict does not write duplicate transaction")

        let resolved = try await processor.forkAndProcess(
            recordID: conflictRecord.id,
            explicitInput: conflictingInput,
            now: now.addingTimeInterval(5)
        )
        guard case .completed(let replacement, let replayed) = resolved else {
            result.fail("editing conflicted request forks into a new keystream entry")
            return
        }
        result.check(!replayed, "forked request commits as a new posting")
        result.check(replacement.id != request.id, "fork gives replacement a new request id")
        result.check(replacement.idempotencyKey != request.idempotencyKey, "fork uses a fresh idempotency key")
        result.check(replacement.forkedFrom == request.id, "replacement records conflict source")
        result.check(replacement.status == .committed, "forked replacement commits")
        result.check(ledger.transactions.count == 2, "forked conflict commits a second distinct transaction")
        result.check(ledger.transactions.contains { $0.amountCents == 9_900 }, "new transaction uses edited fields")

        let archived = try inbox.record(id: request.id)
        result.check(archived?.status == .superseded, "conflicted original is superseded")
        result.check(archived?.supersededBy == replacement.id, "conflicted original links replacement")

        do {
            _ = try inbox.forkAsNew(
                from: request.id,
                explicitInput: conflictingInput,
                now: now.addingTimeInterval(6)
            )
            result.fail("superseded request cannot be forked again")
        } catch let error as QuickAddInboxStoreError {
            if case .invalidTransition = error {
                result.check(true, "superseded request rejects additional fork")
            } else {
                result.fail("superseded request rejects additional fork")
            }
        }
    }

    private static func checkReplayAfterCrashWindow(_ result: inout Result) async throws {
        let directory = try InboxTestFixtures.temporaryDirectory("crash-replay")
        defer { try? FileManager.default.removeItem(at: directory) }

        let now = InboxTestFixtures.now
        let ledger = InboxTestLedger()
        let inbox = QuickAddInboxStore(
            fileURL: directory.appendingPathComponent("inbox.json")
        )
        let coordinator = EntryCoordinator(
            store: ledger,
            journalURL: directory.appendingPathComponent("journal.json")
        )
        let processor = QuickAddInboxProcessor(
            ledger: ledger,
            inbox: inbox,
            coordinator: coordinator
        )

        let request = makeRequest(
            id: "quickadd_replay_case",
            note: "咖啡",
            amountText: "12.00",
            now: now
        )
        _ = try inbox.enqueue(request, now: now)
        let input = InboxTestFixtures.validExpenseInput(
            amountCents: 1_200,
            merchant: "咖啡",
            note: "咖啡",
            categoryId: "exp_food",
            accountId: "acc_cash"
        )

        let claim = try inbox.claim(
            id: request.id,
            expectedRevision: 0,
            explicitInput: input,
            now: now
        )
        guard case .claimed(let processing, _) = claim else {
            result.fail("test setup claims request before simulated crash")
            return
        }
        let committedDirectly = await coordinator.submitQuickAdd(
            note: request.note,
            amountText: request.amountText,
            type: request.type,
            explicitInput: input,
            idempotencyKey: request.idempotencyKey,
            reviewed: false,
            now: now
        )
        guard case .posted(_, let directReplayed) = committedDirectly else {
            result.fail("simulated crash window commits ledger before inbox finish")
            return
        }
        result.check(!directReplayed, "simulated crash setup commits once")
        result.check(ledger.transactions.count == 1, "simulated crash leaves one ledger transaction")
        result.check(
            try inbox.record(id: request.id)?.status == .processing,
            "simulated crash leaves inbox record processing"
        )

        let recovered = try await processor.processExisting(
            recordID: request.id,
            expectedRevision: processing.revision,
            explicitInput: input,
            now: now.addingTimeInterval(121)
        )
        guard case .completed(let recoveredRecord, let replayed) = recovered else {
            result.fail("expired processing request recovers by replaying committed key")
            return
        }
        result.check(replayed, "crash-window retry reports replay")
        result.check(recoveredRecord.postingWasReplay, "replay semantics persist in inbox")
        result.check(recoveredRecord.status == .committed, "crash-window retry finalizes committed record")
        result.check(recoveredRecord.attempts == 2, "crash-window retry records second attempt")
        result.check(ledger.transactions.count == 1, "crash-window replay does not duplicate transaction")
        result.check(
            recoveredRecord.receipt?.transactionId == ledger.transactions.first?.id,
            "recovered receipt points to original transaction"
        )

        let duplicate = try await processor.processExisting(
            recordID: recoveredRecord.id,
            expectedRevision: recoveredRecord.revision,
            explicitInput: input,
            now: now.addingTimeInterval(122)
        )
        if case .completed(let duplicateRecord, let duplicateReplayed) = duplicate {
            result.check(duplicateReplayed, "later duplicate reports replay")
            result.check(duplicateRecord.postingWasReplay, "persisted replay flag stays visible")
        } else {
            result.fail("later duplicate returns completed replay")
        }
        result.check(ledger.transactions.count == 1, "later duplicate still keeps one transaction")
    }

    private static func checkUndoConflictTracking(_ result: inout Result) async throws {
        let directory = try InboxTestFixtures.temporaryDirectory("undo-conflict")
        defer { try? FileManager.default.removeItem(at: directory) }

        let now = InboxTestFixtures.now
        let ledger = InboxTestLedger()
        let inbox = QuickAddInboxStore(
            fileURL: directory.appendingPathComponent("inbox.json")
        )
        let coordinator = EntryCoordinator(
            store: ledger,
            journalURL: directory.appendingPathComponent("journal.json")
        )
        let processor = QuickAddInboxProcessor(
            ledger: ledger,
            inbox: inbox,
            coordinator: coordinator
        )

        let pendingResult = try await processor.submitNew(
            note: "打车",
            amountText: "45.00",
            type: .expense,
            origin: .inApp,
            now: now
        )
        guard case .pendingReview(let pending) = pendingResult else {
            result.fail("undo test setup reaches pending review")
            return
        }
        let input = InboxTestFixtures.validExpenseInput(
            amountCents: 4_500,
            merchant: "打车",
            note: "打车",
            categoryId: "exp_transport",
            accountId: "acc_card"
        )
        let committedResult = try await processor.processExisting(
            recordID: pending.id,
            expectedRevision: pending.revision,
            explicitInput: input,
            now: now.addingTimeInterval(2)
        )
        guard case .completed(let committed, _) = committedResult,
              let originalTransaction = ledger.transactions.first else {
            result.fail("undo test setup commits transaction")
            return
        }

        ledger.transactions[0].merchant = "用户手动修改"
        let blockedUndo = try await processor.undo(
            recordID: committed.id,
            now: now.addingTimeInterval(5)
        )
        guard case .failed(let blockedRecord, let message) = blockedUndo else {
            result.fail("undo rejects manually modified transaction")
            return
        }
        result.check(blockedRecord.status == .committed, "blocked undo keeps committed status")
        result.check(message.contains("不一致"), "blocked undo explains transaction mismatch")
        result.check(blockedRecord.lastError?.contains("不一致") == true, "blocked undo records inbox error")
        result.check(
            blockedRecord.revision == committed.revision + 1,
            "blocked undo records traceable state change"
        )
        result.check(ledger.transactions.count == 1, "blocked undo leaves transaction untouched")

        ledger.transactions[0] = originalTransaction
        let recoveredUndo = try await processor.undo(
            recordID: blockedRecord.id,
            now: now.addingTimeInterval(8)
        )
        guard case .undone(let undone) = recoveredUndo else {
            result.fail("undo succeeds after transaction is restored")
            return
        }
        result.check(undone.status == .undone, "recovered undo updates status")
        result.check(undone.lastError == nil, "recovered undo clears prior error")
        result.check(ledger.transactions.isEmpty, "recovered undo deletes matching transaction")
    }

    private static func makeRequest(
        id: String,
        note: String,
        amountText: String,
        now: Date
    ) -> QuickAddInboxRequest {
        QuickAddInboxRequest(
            id: id,
            idempotencyKey: "quickadd:\(id)",
            createdAt: now,
            origin: .inApp,
            note: note,
            amountText: amountText,
            type: .expense
        )
    }

    private static func runChildren(
        _ argumentLists: [[String]],
        executable: URL,
        barrierURL: URL
    ) throws -> [(status: Int32, output: String)] {
        var launched: [(process: Process, pipe: Pipe)] = []
        for arguments in argumentLists {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            launched.append((process, pipe))
        }
        try Data("go".utf8).write(to: barrierURL)

        return launched.map { item in
            item.process.waitUntilExit()
            let data = item.pipe.fileHandleForReading.readDataToEndOfFile()
            let raw = String(data: data, encoding: .utf8) ?? ""
            let output = raw
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .last ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return (item.process.terminationStatus, output)
        }
    }
}
