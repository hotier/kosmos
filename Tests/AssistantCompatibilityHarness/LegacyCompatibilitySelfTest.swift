import Foundation

enum LegacyCompatibilitySelfTest {
    struct Result: CustomStringConvertible {
        var passed = 0
        var failed = 0
        var details: [String] = []

        var succeeded: Bool { failed == 0 }

        var description: String {
            "Assistant legacy compatibility: \(passed) passed, \(failed) failed"
                + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
        }
    }

    static func run() -> Result {
        var result = Result()
        checkInteractionTypeRawValues(&result)
        checkDateRangeCompatibility(&result)
        checkTaskStatusRawValues(&result)
        checkTaskCodingCompatibility(&result)
        checkLegacyCheckpointDecoding(&result)
        return result
    }

    private static func checkInteractionTypeRawValues(_ result: inout Result) {
        let rawValues = [ToolSideEffect.read, .write, .destructive].map(\.rawValue)
        pass(
            &result,
            rawValues == ["read", "write", "destructive"],
            "side-effect raw values remain stable"
        )
        let confirmation = AgentConfirmation(
            toolName: "delete_transaction",
            summary: "删除交易",
            sideEffect: .destructive,
            argumentsJSON: "{}"
        )
        pass(&result, confirmation.secondPass == false, "confirmation defaults to first-pass")
        pass(&result, confirmation.sideEffect.rawValue == "destructive", "confirmation keeps its side effect")
    }

    private static func checkDateRangeCompatibility(_ result: inout Result) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 12)) else {
            fail(&result, "fixed date range fixture is constructible")
            return
        }
        pass(
            &result,
            AgentDateResolver.range(period: "last_month", start: nil, end: nil, now: now)
                == AgentDateRange(start: "2026-11-01", end: "2026-11-30"),
            "period last_month resolves to the full previous month"
        )
        pass(
            &result,
            AgentDateResolver.range(inQuestion: "上个月花了多少", now: now)
                == AgentDateRange(start: "2026-11-01", end: "2026-11-30"),
            "explicit relative date in a question resolves consistently"
        )
        pass(
            &result,
            AgentDateResolver.range(period: nil, start: "2026-12-01", end: "2026-12-16", now: now)
                == AgentDateRange(start: "2026-12-01", end: "2026-12-16"),
            "explicit start and end dates remain accepted"
        )
        pass(
            &result,
            AgentDateResolver.range(period: nil, start: "2026-12-16", end: "2026-12-01", now: now) == nil,
            "reversed explicit date ranges remain rejected"
        )
        pass(
            &result,
            AgentDateResolver.range(inQuestion: "上个月和本月对比", now: now) == nil,
            "multi-period questions remain unnormalized"
        )
    }

    private static func checkTaskStatusRawValues(_ result: inout Result) {
        let rawValues = [
            AgentTaskStatus.pending,
            .running,
            .completed,
            .failed,
            .cancelled,
            .awaitingConfirmation,
        ].map(\.rawValue)
        pass(
            &result,
            rawValues == [
                "pending",
                "running",
                "completed",
                "failed",
                "cancelled",
                "awaitingConfirmation",
            ],
            "task status raw values match the historical agent_task schema"
        )
        for rawValue in rawValues {
            pass(
                &result,
                AgentTaskStatus(rawValue: rawValue)?.rawValue == rawValue,
                "task status decodes historical raw value \(rawValue)"
            )
        }
    }

    private static func checkTaskCodingCompatibility(_ result: inout Result) {
        let task = AgentTask(
            id: "task_legacy",
            question: "上个月花了多少",
            status: .awaitingConfirmation,
            createdAt: 1_700_000_000,
            finishedAt: 1_700_000_005,
            stepsUsed: 3,
            toolCalls: 2,
            answer: nil,
            failureReason: nil
        )
        do {
            let data = try JSONEncoder().encode(task)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                fail(&result, "task JSON encodes as an object")
                return
            }
            let expectedKeys: Set<String> = [
                "id", "question", "status", "createdAt", "finishedAt", "stepsUsed", "toolCalls",
            ]
            pass(
                &result,
                Set(object.keys) == expectedKeys,
                "task JSON omits nil optionals like the historical encoding"
            )
            pass(
                &result,
                object["status"] as? String == "awaitingConfirmation",
                "task JSON keeps the historical status raw value"
            )
            pass(
                &result,
                !object.keys.contains("answer") && !object.keys.contains("failureReason"),
                "empty optional task fields preserve the historical omitted-key behavior"
            )
        } catch {
            fail(&result, "task encoding threw: \(error)")
        }

        let legacyJSON = """
        {
          "id": "task_old",
          "question": "上个月支出",
          "status": "cancelled",
          "createdAt": 1700000000,
          "finishedAt": 1700000001,
          "stepsUsed": 2,
          "toolCalls": 1,
          "answer": null,
          "failureReason": "用户停止"
        }
        """
        do {
            let task = try JSONDecoder().decode(AgentTask.self, from: Data(legacyJSON.utf8))
            pass(&result, task.id == "task_old", "historical task id remains readable")
            pass(&result, task.status.rawValue == "cancelled", "historical cancelled task remains readable")
            pass(&result, task.failureReason == "用户停止", "historical failure reason remains readable")
            pass(&result, task.answer == nil && task.finishedAt == 1_700_000_001, "historical optional task fields remain readable")
        } catch {
            fail(&result, "task decoding threw: \(error)")
        }
    }

    private static func checkLegacyCheckpointDecoding(_ result: inout Result) {
        let fixture = """
        [
          {"type":"user","text":"上个月花了多少"},
          {"type":"assistantText","text":"我来查一下"},
          {
            "type":"assistantToolCall",
            "call":{
              "id":"call_1",
              "name":"query_summary",
              "argumentsJSON":"{\\"start\\":\\"2026-11-01\\",\\"end\\":\\"2026-11-30\\"}"
            }
          },
          {"type":"toolResult","toolName":"query_summary","text":"支出 123.00","ok":true},
          {"type":"toolResult","toolName":"query_summary","text":"超时","ok":false}
        ]
        """
        let expected: [AgentMessage] = [
            .user("上个月花了多少"),
            .assistantText("我来查一下"),
            .assistantToolCall(AgentModelToolCall(
                id: "call_1",
                name: "query_summary",
                argumentsJSON: "{\"start\":\"2026-11-01\",\"end\":\"2026-11-30\"}"
            )),
            .toolResult(toolName: "query_summary", text: "支出 123.00", ok: true),
            .toolResult(toolName: "query_summary", text: "超时", ok: false),
        ]
        do {
            let decoded = try JSONDecoder().decode([AgentMessage].self, from: Data(fixture.utf8))
            pass(&result, decoded == expected, "every historical checkpoint message shape remains decodable")

            let encoded = try JSONEncoder().encode(decoded)
            guard let array = try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]] else {
                fail(&result, "checkpoint re-encodes as a JSON array")
                return
            }
            pass(
                &result,
                array.compactMap { $0["type"] as? String } == [
                    "user", "assistantText", "assistantToolCall", "toolResult", "toolResult",
                ],
                "checkpoint type discriminators remain unchanged"
            )
            if array.count == 5,
               let call = array[2]["call"] as? [String: Any] {
                pass(
                    &result,
                    Set(call.keys) == ["id", "name", "argumentsJSON"],
                    "checkpoint tool call keys remain unchanged"
                )
            } else {
                fail(&result, "checkpoint tool call object is readable")
            }
            pass(
                &result,
                Set(array[3].keys) == ["type", "toolName", "text", "ok"],
                "checkpoint tool result keys remain unchanged"
            )

            let redecoded = try JSONDecoder().decode([AgentMessage].self, from: encoded)
            pass(&result, redecoded == expected, "checkpoint round-trip preserves all values")
        } catch {
            fail(&result, "checkpoint decoding threw: \(error)")
        }
    }

    private static func pass(_ result: inout Result, _ condition: Bool, _ message: String) {
        if condition {
            result.passed += 1
        } else {
            result.failed += 1
            result.details.append("FAIL: \(message)")
        }
    }

    private static func fail(_ result: inout Result, _ message: String) {
        result.failed += 1
        result.details.append("FAIL: \(message)")
    }
}

enum AppDate {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func parseDay(_ value: String) -> Date? {
        formatter.date(from: value)
    }
}
