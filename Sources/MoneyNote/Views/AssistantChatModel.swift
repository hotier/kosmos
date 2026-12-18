import SwiftUI

// MARK: - AI 聊天面板的消息模型（跨 sheet 生命周期保留）
/// 之前 `messages` 是 `AssistantSheetView` 的 `@State` —— sheet 一关就销毁、下次再开为空。
/// 改放到 `@Observable` 的 AssistantChatModel（App 级注入 .environment），sheet 关开都在。

/// 等待按顺序识别的消费截图（首页相册/拍照送入时若会话正忙，先进入队列）。
struct PendingAssistantImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct ChatMessage: Identifiable {
    enum Role { case user, assistant }
    typealias StepsTerminalState = AssistantProcessTerminalState
    enum ReceiptIssue: Equatable, Sendable {
        case transactionDeleted
        case transactionModified
        case undoRecordUnavailable
    }
    let id = UUID()
    let role: Role
    var text: String
    var bill: BillInfo? = nil
    /// 用户发送的图片（相册/拍照）
    var image: UIImage? = nil
    /// 已入账的账单 id（「已为你创建账单」卡）
    var createdTxId: String? = nil
    var commitID: String? = nil
    /// 回执是否命中此前已入账记录；重放不会重复写入账本。
    var wasReplayed: Bool = false
    /// 创建回执时的预期交易快照，用于实时判断账本交易是否被修改。
    var committedTransactionSnapshot: Transaction? = nil
    /// 回执进入终态后的原因（删除 / 修改 / 撤销日志缺失）。
    var receiptIssue: ReceiptIssue? = nil
    var undone: Bool = false
    var confirmed: Bool = false
    var isConfirming: Bool = false
    var reviewNotes: [String] = []
    var receiptUri: String? = nil
    var captureLocation: String? = nil
    var captureFingerprint: String? = nil
    var captureIndex: Int? = nil
    /// Assistant 处理过程的每一步—— 不覆盖，可展开收起
    var steps: [AgentStep] = []
    /// 模型原始思考通道（与正文分离）；只在处理过程的展开区域展示。
    var reasoningText: String = ""
    /// 「过程」折叠块是否展开（ChatGPT 风格）
    var stepsExpanded: Bool = false
    /// 助手过程块的终态；运行中由 isRunning 覆盖，结束后用于区分完成/取消/失败。
    var stepsTerminalState: StepsTerminalState = .completed
}

@Observable
@MainActor
final class AssistantChatModel {
    /// 会话消息（按时间正序）
    var messages: [ChatMessage] = []
    /// 本会话的「思考」开关（只影响当前会话，不写设置）
    var thinkingEnabled: Bool = false
    /// 当前是否有请求正在运行；放在会话模型中，避免关闭并重开面板后并发启动。
    var isRunning: Bool = false
    /// 已进入不可安全中断的账本写入阶段。
    var isCommitting: Bool = false
    /// 等待当前任务结束后按顺序识别的图片队列。
    var pendingImages: [PendingAssistantImage] = []
    /// 待用户确认的写操作（执行器发起）—— UI 显示确认卡
    var pendingConfirmation: AgentConfirmation? = nil
    /// 当前/最近的 Assistant 任务（task id / 状态 / 计数）—— 用于展示 & 恢复
    var currentTask: AgentTask? = nil
    /// 最近的任务列表（有界，最近 20 条）—— 「恢复」时可看到上次做到哪
    var recentTasks: [AgentTask] = []

    /// 取消标志：UI 点「停止」→ true；管线在模型流与操作边界检查
    var cancelRequested: Bool = false
    /// 上次失败任务的 id；V2 允许从原始问题安全重跑，不会重复提交未确认的写入。
    var resumableTaskId: String? = nil
    /// 上一轮成功查询的结构化条件，供“那收入呢”等最小追问继承。
    var lastQueryContext: AssistantQueryContext? = nil
    /// 代码维护的会话状态：最近查询条件 + 已执行工具，供工具代理下一轮规划与追问继承。
    var lastAgentState: AssistantAgentState? = nil

    /// With continuation：管线的 confirm 回调 await 这里，等用户点「确认 / 取消」
    @ObservationIgnored private var confirmationContinuation: CheckedContinuation<Bool, Never>?

    func append(_ message: ChatMessage) {
        messages.append(message)
    }

    /// 为当前流式回答分配唯一气泡；后续 step 与 partial 都只更新这个 id。
    func ensureAssistantResponseSlot(_ messageID: UUID?) -> UUID {
        if let messageID,
           messages.contains(where: { $0.id == messageID }) {
            return messageID
        }
        let message = ChatMessage(role: .assistant, text: "")
        messages.append(message)
        return message.id
    }

    func appendAgentStep(
        to messageID: UUID,
        kind: AgentStepType,
        text: String
    ) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        messages[index].steps.append(AgentStep(kind: kind, text: text))
    }

    func updateAssistantPartial(
        _ text: String,
        for messageID: UUID
    ) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        messages[index].text = text
    }

    func updateAssistantReasoning(
        _ text: String,
        for messageID: UUID
    ) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        messages[index].reasoningText = text
    }

    /// 更新执行中的临时状态，不把“加载模型/读取图片”等阶段沉淀成可展开的步骤。
    func updateAssistantStatus(
        _ text: String,
        for messageID: UUID
    ) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        if let stepIndex = messages[index].steps.lastIndex(where: { $0.kind == .thinking }) {
            guard messages[index].steps[stepIndex].text != text else { return }
            messages[index].steps[stepIndex].text = text
        } else {
            messages[index].steps.append(AgentStep(kind: .thinking, text: text))
        }
    }

    func finalizeAssistantResponse(
        _ messageID: UUID,
        text: String,
        terminalState: AssistantProcessTerminalState
    ) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        messages[index].text = text
        messages[index].stepsTerminalState = terminalState
    }

    func enqueuePendingImage(_ image: UIImage) {
        pendingImages.append(PendingAssistantImage(image: image))
    }

    func dequeuePendingImage() -> PendingAssistantImage? {
        guard !pendingImages.isEmpty else { return nil }
        return pendingImages.removeFirst()
    }

    func clearPendingImages() {
        pendingImages.removeAll()
    }

    /// 确认中、运行中或不可中断的写入阶段都不能重置会话。
    var canStartNewConversation: Bool {
        !isRunning && !isCommitting && pendingConfirmation == nil
    }

    /// 清空当前对话上下文，开始一段全新的会话；保留用户的思考模式偏好。
    @discardableResult
    func startNewConversation() -> Bool {
        guard canStartNewConversation else { return false }
        messages.removeAll()
        pendingImages.removeAll()
        currentTask = nil
        resumableTaskId = nil
        lastQueryContext = nil
        lastAgentState = nil
        cancelRequested = false
        return true
    }

    /// 记下这次 task 的状态（run 前 → running，run 后 → completed/failed）
    func recordTask(_ t: AgentTask) {
        currentTask = t
        if let i = recentTasks.firstIndex(where: { $0.id == t.id }) { recentTasks[i] = t }
        else { recentTasks.insert(t, at: 0); if recentTasks.count > 20 { recentTasks.removeLast() } }
    }

    /// 执行器发起确认请求 → 挂起直到用户回答
    func askConfirmation(_ c: AgentConfirmation) async -> Bool {
        if let previous = confirmationContinuation {
            confirmationContinuation = nil
            previous.resume(returning: false)
        }
        return await withCheckedContinuation { cc in
            confirmationContinuation = cc
            pendingConfirmation = c
        }
    }

    func cancelPendingConfirmation() {
        pendingConfirmation = nil
        if let continuation = confirmationContinuation {
            confirmationContinuation = nil
            continuation.resume(returning: false)
        }
    }

    /// UI 按钮调用：用户点了确认 / 取消
    func respondConfirmation(_ ok: Bool) {
        pendingConfirmation = nil
        if let cc = confirmationContinuation {
            confirmationContinuation = nil
            cc.resume(returning: ok)
        }
    }
}
