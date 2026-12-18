#if DEBUG
import Foundation

@main
struct DebugAITraceSelfTest {
    static func main() throws {
        let store = DebugAITraceStore(maxCount: 2, maxFieldCharacters: 1_024)
        let first = store.begin(kind: .imageBill, modelID: "qwen", stage: .loadingModel)
        store.transition(first, to: .inference)
        store.recordStreamProgress(first, rawOutput: "{\"amount\":12.5", phase: .streaming)
        store.finish(
            first,
            status: .succeeded,
            stage: .completed,
            rawOutput: "{\"amount\":12.5}",
            parsedCount: 1
        )

        var snapshot = store.snapshot()
        assert(snapshot.records.count == 1)
        assert(snapshot.records[0].operationID == first.operationID)
        assert(snapshot.records[0].firstTokenAt != nil)
        assert(snapshot.records[0].durationMilliseconds != nil)
        assert(snapshot.records[0].stages.count == 4)

        let second = store.begin(kind: .textBill, modelID: "qwen")
        store.finish(second, status: .failed, error: "boom")
        let third = store.begin(kind: .modelLoad, modelID: "qwen")
        store.finish(third, status: .succeeded)

        snapshot = store.snapshot()
        assert(snapshot.records.count == 2)
        assert(snapshot.records.map(\.operationID) == [third.operationID, second.operationID])

        let revisionBeforeClear = store.revisionSnapshot()
        let afterSecond = store.snapshot(afterRevision: revisionBeforeClear - 1)
        assert(afterSecond.records.count == 1)
        assert(afterSecond.records[0].operationID == third.operationID)

        let rawText = "ok api_key=sk-1234567890abcdef path=/var/mobile/Containers/secret/token=raw"
        let redacted = DebugAITraceRedactor.redact(
            rawText,
            sensitiveValues: ["token=raw"]
        )
        assert(!redacted.contains("sk-"))
        assert(!redacted.contains("/var/mobile"))
        assert(!redacted.contains("token=raw"))

        let safe = store.snapshot(
            redaction: DebugAITraceRedaction(
                sensitiveValues: ["qwen"],
                includeRawContent: false
            )
        )
        assert(safe.records.allSatisfy { $0.modelID == "<redacted>" })
        assert(safe.records.allSatisfy { $0.rawOutput == nil && $0.ocrText == nil })

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(DebugAITraceSnapshot.self, from: data)
        assert(decoded.revision == snapshot.revision)

        let clearedRevision = store.clear()
        assert(clearedRevision > revisionBeforeClear)
        assert(store.snapshot().records.isEmpty)
        print("DebugAITrace self-test passed")
    }
}
#endif
