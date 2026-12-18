import Foundation

/// 助手步骤类型（Pipeline 的 onStep 发出的每一步）。
enum AgentStepType: String, Codable, Sendable {
    case thinking
    case assistantMessage
    case toolCall
    case toolResult
    case validationError
    case awaitingConfirmation
    case completed
    case failed
}

/// Assistant 内部过程事件；UI 会把它归并成用户可读的领域动作。
struct AgentStep: Identifiable, Equatable, Sendable {
    let id = UUID()
    var kind: AgentStepType
    var text: String
}

enum AssistantProcessTerminalState: Equatable, Sendable {
    case completed
    case cancelled
    case failed
}

enum AssistantActivityKind: Equatable, Sendable {
    case recognizeReceipt
    case query
    case addTransaction
    case updateTransaction
    case deleteTransaction
    case setBudget
    case transfer
    case confirmation
    case processing
}

enum AssistantActivityState: Equatable, Sendable {
    case running
    case waitingConfirmation
    case completed
    case failed
    case stopped
}

/// 一条面向用户的动作。调用开始与结果合并到同一条，不再分别展示“调用工具/工具结果”。
struct AssistantProcessActivity: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: AssistantActivityKind
    let operationType: String?
    var state: AssistantActivityState
    var title: String
    var detail: String?
    let isTransient: Bool

    init(
        id: UUID = UUID(),
        kind: AssistantActivityKind,
        operationType: String? = nil,
        state: AssistantActivityState,
        title: String,
        detail: String? = nil,
        isTransient: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.operationType = operationType
        self.state = state
        self.title = title
        self.detail = detail
        self.isTransient = isTransient
    }
}

struct AssistantProcessDisplayModel: Equatable, Sendable {
    let activities: [AssistantProcessActivity]
    let headerTitle: String
    let accessibilityLabel: String
    let terminalIconName: String
    let needsWarning: Bool

    var hasContent: Bool {
        !activities.isEmpty
    }
}

/// 把内部 `AgentStep` 归并成与 ChatGPT 类似的用户动作时间线。
enum AssistantProcessPresentation {
    static func model(
        for steps: [AgentStep],
        terminalState: AssistantProcessTerminalState,
        isActive: Bool
    ) -> AssistantProcessDisplayModel {
        var activities = buildActivities(steps)
        if !isActive {
            finalize(&activities, terminalState: terminalState)
        }

        if isActive {
            if activities.isEmpty {
                activities.append(AssistantProcessActivity(
                    kind: .processing,
                    state: .running,
                    title: activeStatus(steps: steps, activities: activities),
                    isTransient: true
                ))
            }
        } else if activities.isEmpty {
            switch terminalState {
            case .cancelled:
                activities.append(AssistantProcessActivity(
                    kind: .processing,
                    state: .stopped,
                    title: "处理已停止"
                ))
            case .failed:
                activities.append(AssistantProcessActivity(
                    kind: .processing,
                    state: .failed,
                    title: "处理未完成"
                ))
            case .completed:
                break
            }
        }

        let headerTitle: String
        if isActive {
            headerTitle = activeStatus(steps: steps, activities: activities)
        } else {
            headerTitle = terminalHeader(
                activities: activities,
                terminalState: terminalState
            )
        }
        let needsWarning = terminalState == .failed
            || activities.contains(where: { $0.state == .failed })
        let icon: String
        if terminalState == .cancelled {
            icon = "stop.circle"
        } else if needsWarning {
            icon = "exclamationmark.triangle.fill"
        } else {
            icon = "checkmark.circle"
        }
        return AssistantProcessDisplayModel(
            activities: activities,
            headerTitle: headerTitle,
            accessibilityLabel: accessibilityLabel(
                activities: activities,
                headerTitle: headerTitle,
                terminalState: terminalState,
                isActive: isActive
            ),
            terminalIconName: icon,
            needsWarning: needsWarning
        )
    }

    // MARK: - 归并规则

    private static func buildActivities(_ steps: [AgentStep]) -> [AssistantProcessActivity] {
        var activities: [AssistantProcessActivity] = []
        var openIndex: Int?

        func append(_ activity: AssistantProcessActivity) {
            activities.append(activity)
            openIndex = activities.count - 1
        }

        func closeOpenActivity() {
            openIndex = nil
        }

        for step in steps {
            let text = step.text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch step.kind {
            case .toolCall:
                if let operation = operationName(in: text) {
                    if let index = openIndex,
                       activities[index].state == .running
                           || activities[index].state == .waitingConfirmation {
                        activities[index].state = .completed
                        activities[index].title = completedTitle(
                            for: activities[index].operationType
                        )
                    }
                    let copy = copy(for: operation)
                    append(AssistantProcessActivity(
                        kind: copy.kind,
                        operationType: operation,
                        state: .running,
                        title: copy.runningTitle
                    ))
                } else if let index = openIndex,
                          isOperationProgress(text) {
                    activities[index].detail = text
                }

            case .toolResult:
                if let index = openIndex {
                    activities[index].state = .completed
                    activities[index].title = completedTitle(
                        for: activities[index].operationType
                    )
                    activities[index].detail = cleanedResult(text)
                    closeOpenActivity()
                } else if !text.isEmpty {
                    activities.append(AssistantProcessActivity(
                        kind: .processing,
                        state: .completed,
                        title: "已完成处理",
                        detail: text
                    ))
                }

            case .awaitingConfirmation:
                let summary = strippingPrefix(
                    ["等待确认：", "再次确认（不可恢复）：", "等待确认:", "再次确认:"],
                    from: text
                )
                if let index = openIndex {
                    activities[index].state = .waitingConfirmation
                    activities[index].title = "等待你确认"
                    activities[index].detail = summary
                } else {
                    append(AssistantProcessActivity(
                        kind: .confirmation,
                        state: .waitingConfirmation,
                        title: "等待你确认",
                        detail: summary
                    ))
                }

            case .validationError:
                if let index = openIndex {
                    activities[index].state = .failed
                    activities[index].title = failedTitle(
                        for: activities[index].operationType
                    )
                    activities[index].detail = text
                    closeOpenActivity()
                } else if let last = activities.indices.last,
                          activities[last].state == .failed {
                    activities[last].detail = text
                } else {
                    activities.append(AssistantProcessActivity(
                        kind: .processing,
                        state: .failed,
                        title: "校验未通过",
                        detail: text
                    ))
                }

            case .failed:
                if text == "用户停止" {
                    continue
                }
                if let index = openIndex {
                    activities[index].state = .failed
                    activities[index].title = failedTitle(
                        for: activities[index].operationType
                    )
                    activities[index].detail = text
                    closeOpenActivity()
                } else if let last = activities.indices.last,
                          activities[last].state == .failed {
                    if activities[last].detail == nil {
                        activities[last].detail = text
                    }
                } else {
                    activities.append(AssistantProcessActivity(
                        kind: .processing,
                        state: .failed,
                        title: "处理未完成",
                        detail: text
                    ))
                }

            case .thinking:
                guard let vision = visionState(for: text) else { continue }
                switch vision {
                case .running:
                    if let index = openIndex,
                       activities[index].kind == .recognizeReceipt {
                        activities[index].state = .running
                        activities[index].title = text
                    } else {
                        append(AssistantProcessActivity(
                            kind: .recognizeReceipt,
                            state: .running,
                            title: text
                        ))
                    }
                case .completed:
                    updateRecognizeActivity(
                        &activities,
                        openIndex: &openIndex,
                        state: .completed,
                        title: "已识别账单",
                        detail: nil
                    )
                case .failed:
                    updateRecognizeActivity(
                        &activities,
                        openIndex: &openIndex,
                        state: .failed,
                        title: "识别账单未完成",
                        detail: nil
                    )
                case .stopped:
                    updateRecognizeActivity(
                        &activities,
                        openIndex: &openIndex,
                        state: .stopped,
                        title: "处理已停止",
                        detail: nil
                    )
                }

            case .assistantMessage, .completed:
                continue
            }
        }
        return activities
    }

    private static func finalize(
        _ activities: inout [AssistantProcessActivity],
        terminalState: AssistantProcessTerminalState
    ) {
        for index in activities.indices {
            switch activities[index].state {
            case .running, .waitingConfirmation:
                switch terminalState {
                case .completed:
                    activities[index].state = .completed
                    activities[index].title = completedTitle(
                        for: activities[index].operationType
                    )
                case .cancelled:
                    activities[index].state = .stopped
                    activities[index].title = "处理已停止"
                case .failed:
                    activities[index].state = .failed
                    activities[index].title = failedTitle(
                        for: activities[index].operationType
                    )
                }
            case .completed:
                if terminalState == .cancelled,
                   let detail = activities[index].detail,
                   detail.hasPrefix("已取消") || detail.hasPrefix("已停止") {
                    activities[index].state = .stopped
                    activities[index].title = "处理已停止"
                }
            case .failed, .stopped:
                continue
            }
        }
    }

    private static func updateRecognizeActivity(
        _ activities: inout [AssistantProcessActivity],
        openIndex: inout Int?,
        state: AssistantActivityState,
        title: String,
        detail: String?
    ) {
        if let index = openIndex,
           activities[index].kind == .recognizeReceipt {
            activities[index].state = state
            activities[index].title = title
            activities[index].detail = detail
        } else {
            activities.append(AssistantProcessActivity(
                kind: .recognizeReceipt,
                state: state,
                title: title,
                detail: detail
            ))
        }
        openIndex = nil
    }

    // MARK: - 文案与状态

    private struct ActivityCopy {
        let kind: AssistantActivityKind
        let runningTitle: String
        let completedTitle: String
        let failedTitle: String
    }

    private static func copy(for operation: String) -> ActivityCopy {
        switch operation {
        case "query_summary":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在汇总收支…",
                completedTitle: "已汇总收支",
                failedTitle: "汇总收支未完成"
            )
        case "query_categories":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在统计分类支出…",
                completedTitle: "已统计分类支出",
                failedTitle: "统计分类支出未完成"
            )
        case "query_top":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在查看大额排行…",
                completedTitle: "已查看大额排行",
                failedTitle: "查看大额排行未完成"
            )
        case "query_transactions":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在查询账目明细…",
                completedTitle: "已查询账目明细",
                failedTitle: "查询账目明细未完成"
            )
        case "query_monthly_trend":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在分析月度趋势…",
                completedTitle: "已分析月度趋势",
                failedTitle: "分析月度趋势未完成"
            )
        case "search_transactions":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在搜索账目明细…",
                completedTitle: "已搜索账目明细",
                failedTitle: "搜索账目明细未完成"
            )
        case "list_recent":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在查看最近记录…",
                completedTitle: "已查看最近记录",
                failedTitle: "查看最近记录未完成"
            )
        case "list_categories":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在读取分类…",
                completedTitle: "已读取分类",
                failedTitle: "读取分类未完成"
            )
        case "list_accounts":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在读取账户…",
                completedTitle: "已读取账户",
                failedTitle: "读取账户未完成"
            )
        case "query_budget":
            return ActivityCopy(
                kind: .query,
                runningTitle: "正在查看预算…",
                completedTitle: "已查看预算",
                failedTitle: "查看预算未完成"
            )
        case "add_transaction":
            return ActivityCopy(
                kind: .addTransaction,
                runningTitle: "正在记录账目…",
                completedTitle: "已记录账目",
                failedTitle: "记录账目未完成"
            )
        case "update_transaction":
            return ActivityCopy(
                kind: .updateTransaction,
                runningTitle: "正在更新账目…",
                completedTitle: "已更新账目",
                failedTitle: "更新账目未完成"
            )
        case "delete_transaction":
            return ActivityCopy(
                kind: .deleteTransaction,
                runningTitle: "正在删除账目…",
                completedTitle: "已删除账目",
                failedTitle: "删除账目未完成"
            )
        case "set_budget":
            return ActivityCopy(
                kind: .setBudget,
                runningTitle: "正在设置预算…",
                completedTitle: "已设置预算",
                failedTitle: "设置预算未完成"
            )
        case "transfer":
            return ActivityCopy(
                kind: .transfer,
                runningTitle: "正在处理转账…",
                completedTitle: "已处理转账",
                failedTitle: "转账未完成"
            )
        default:
            return ActivityCopy(
                kind: .processing,
                runningTitle: "正在处理…",
                completedTitle: "已完成处理",
                failedTitle: "处理未完成"
            )
        }
    }

    private static func completedTitle(for operation: String?) -> String {
        guard let operation else { return "已完成处理" }
        return copy(for: operation).completedTitle
    }

    private static func failedTitle(for operation: String?) -> String {
        guard let operation else { return "处理未完成" }
        return copy(for: operation).failedTitle
    }

    private static func activeStatus(
        steps: [AgentStep],
        activities: [AssistantProcessActivity]
    ) -> String {
        guard let last = steps.last else {
            return activities.last?.title ?? "正在处理…"
        }
        let text = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch last.kind {
        case .thinking:
            if text == "正在综合账本事实" || text == "正在组织通用回答" {
                return "正在整理回答…"
            }
            if text == "已完成请求理解" {
                return "正在处理请求…"
            }
            if text.contains("理解请求") || text == "澄清请求" {
                return "正在理解你的问题…"
            }
            if text.hasPrefix("正在") {
                return text
            }
            return "正在处理…"
        case .toolCall:
            if let operation = operationName(in: text) {
                return copy(for: operation).runningTitle
            }
            if text == "硬校验通过，已自动入账" {
                return "正在写入账本…"
            }
            if text == "命中幂等记录，未重复入账" {
                return "正在确认入账结果…"
            }
            if text.contains("理解请求") || text == "澄清请求" {
                return "正在理解你的问题…"
            }
            return activities.last?.title ?? "正在处理…"
        case .toolResult:
            return "正在整理结果…"
        case .awaitingConfirmation:
            return "等待你确认…"
        case .validationError:
            return "正在调整处理方式…"
        case .failed:
            return text == "用户停止" ? "处理已停止" : "正在调整处理方式…"
        case .assistantMessage, .completed:
            return "正在整理回答…"
        }
    }

    private static func terminalHeader(
        activities: [AssistantProcessActivity],
        terminalState: AssistantProcessTerminalState
    ) -> String {
        switch terminalState {
        case .cancelled:
            return activities.last(where: { $0.state == .stopped })?.title
                ?? "处理已停止"
        case .failed:
            return activities.last(where: { $0.state == .failed })?.title
                ?? "处理未完成"
        case .completed:
            if let failed = activities.last(where: { $0.state == .failed }) {
                return failed.title
            }
            if activities.count == 1 {
                return activities[0].title
            }
            if activities.count > 1 {
                return "已完成 \(activities.count) 项操作"
            }
            return "已完成"
        }
    }

    private static func accessibilityLabel(
        activities: [AssistantProcessActivity],
        headerTitle: String,
        terminalState: AssistantProcessTerminalState,
        isActive: Bool
    ) -> String {
        if isActive { return headerTitle }
        switch terminalState {
        case .cancelled:
            return "\(headerTitle)，已停止"
        case .failed:
            return headerTitle
        case .completed:
            if activities.count > 1 {
                return "已完成处理过程，共 \(activities.count) 项操作"
            }
            return "\(headerTitle)，1 项操作"
        }
    }

    // MARK: - 文本解析

    private static func operationName(in text: String) -> String? {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard tokens.first == "执行", tokens.count >= 2 else { return nil }
        let operation = String(tokens[1])
        return operation == "reply" ? nil : operation
    }

    private static func isOperationProgress(_ text: String) -> Bool {
        text == "硬校验通过，已自动入账"
            || text == "命中幂等记录，未重复入账"
    }

    private static func cleanedResult(_ text: String) -> String {
        strippingPrefix(["已记账：", "已修改：", "已删除："], from: text)
    }

    private static func strippingPrefix(
        _ prefixes: [String],
        from text: String
    ) -> String {
        for prefix in prefixes where text.hasPrefix(prefix) {
            return String(text.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private enum RecognizeOutcome {
        case running
        case completed
        case failed
        case stopped
    }

    private static let visionProgressTexts: Set<String> = [
        VisionRecognitionStage.preparingImage.statusText,
        VisionRecognitionStage.loadingModel.statusText,
        VisionRecognitionStage.understandingImage.statusText,
        VisionRecognitionStage.parsingOutput.statusText,
        VisionRecognitionStage.normalizingResult.statusText,
        VisionRecognitionStage.submittingEntry.statusText,
    ]

    private static func visionState(for text: String) -> RecognizeOutcome? {
        if visionProgressTexts.contains(text) { return .running }
        switch text {
        case "已完成识别与账单处理":
            return .completed
        case "已识别，账单校验未通过", "识别完成，未生成可用账目", "识别未完成":
            return .failed
        case "识别已停止":
            return .stopped
        default:
            return nil
        }
    }
}
