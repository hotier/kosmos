#if DEBUG
import Foundation

enum AssistantStreamDemo {
    private static let enabledKey = "MONEYNOTE_AI_STREAM_DEMO"
    private static let delayKey = "MONEYNOTE_AI_STREAM_DEMO_DELAY_MS"

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment[enabledKey] == "1"
    }

    static var shouldAutoOpen: Bool {
        isEnabled
    }

    static var delayMilliseconds: Int {
        let raw = ProcessInfo.processInfo.environment[delayKey]
        let value = raw.flatMap(Int.init) ?? 650
        return min(max(value, 80), 5_000)
    }
}

extension AssistantChatModel {
    /// 不调用模型、不写账本，只驱动真实消息模型与 SwiftUI 展示。
    func runAssistantStreamDemo(delayMilliseconds: Int) async {
        messages.removeAll()
        pendingImages.removeAll()
        pendingConfirmation = nil
        resumableTaskId = nil
        lastQueryContext = nil
        thinkingEnabled = true

        messages.append(ChatMessage(
            role: .user,
            text: "帮我分析本月支出，并给一条省钱建议"
        ))
        let messageID = ensureAssistantResponseSlot(nil)

        func pause(_ multiplier: Double = 1) async throws {
            let nanoseconds = UInt64(
                (Double(delayMilliseconds) * multiplier * 1_000_000).rounded()
            )
            try await Task.sleep(nanoseconds: nanoseconds)
            try Task.checkCancellation()
            if cancelRequested {
                throw CancellationError()
            }
        }

        func append(_ kind: AgentStepType, _ text: String) {
            appendAgentStep(to: messageID, kind: kind, text: text)
        }

        do {
            try await pause(0.6)
            append(.thinking, "正在理解你的问题…")

            try await pause()
            append(
                .toolCall,
                #"执行 query_transactions {"period":"this_month","type":"expense","fields":["incomeCents","expenseCents"]}"#
            )

            try await pause()
            append(.toolResult, "查到 6 笔支出，合计 ¥486.50。")

            try await pause()
            append(.thinking, "正在综合账本事实")

            let chunks = [
                "## 本月支出概览\n\n",
                "你本月记录了 **6 笔**支出，共 **¥486.50**。",
                "\n\n- 餐饮占 42%，是最大支出类别。\n",
                "- 若每周少点两次外卖，预计可节省约 ¥120。",
                "\n\n需要我继续查看具体是哪几笔吗？",
            ]
            var visibleText = ""
            for chunk in chunks {
                try await pause()
                visibleText += chunk
                updateAssistantPartial(visibleText, for: messageID)
            }

            append(.assistantMessage, visibleText)
            append(.completed, "完成")
            finalizeAssistantResponse(
                messageID,
                text: visibleText,
                terminalState: .completed
            )
        } catch is CancellationError {
            append(.failed, "用户停止")
            finalizeAssistantResponse(
                messageID,
                text: "已停止。",
                terminalState: .cancelled
            )
        } catch {
            append(.failed, "模拟流异常")
            finalizeAssistantResponse(
                messageID,
                text: "模拟流未能完成：\(error.localizedDescription)",
                terminalState: .failed
            )
        }
    }
}
#endif
