import Foundation

/// 上一轮只读查询的结构化条件，用于“那收入呢”“那分类呢”这类最小指代。
struct AssistantQueryContext: Codable, Equatable, Sendable {
    let operationType: String
    let kind: String?
    let limit: Int?
    let start: String?
    let end: String?
    let month: String?
    let sourceOperation: AssistantOperationDTO?

    init(
        operationType: String,
        kind: String?,
        limit: Int?,
        start: String?,
        end: String?,
        month: String?,
        sourceOperation: AssistantOperationDTO? = nil
    ) {
        self.operationType = operationType
        self.kind = kind
        self.limit = limit
        self.start = start
        self.end = end
        self.month = month
        self.sourceOperation = sourceOperation
    }
}

/// 只接管有明确指代标记的追问；普通问题仍交给规则或模型。
enum AssistantFollowUpIntentParser {
    static func parse(_ rawQuestion: String,
                      context: AssistantQueryContext,
                      categories: [Category] = [],
                      accounts: [Account] = [],
                      now: Date = Date()) -> AssistantIntentEnvelope? {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, context.operationType != "reply" else { return nil }
        let newPeriodRange = AssistantRuleIntentParser.resolvedDateRange(
            in: question,
            now: now
        )
        let topLimit = limitSelection(in: question)
        let categoryBreakdownRequested = requestsCategoryBreakdown(question)
        let detailRequested = requestsSpendDetail(question)
        let referential = containsReferentialReference(question)
        #if DEBUG
        if question.contains("买") {
            let debugDefer = shouldDeferToNewIntent(question, context: context)
            let debugCodes = question.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: ",")
            print("DBG parse question=\(question) codes=\(debugCodes) detail=\(detailRequested) defer=\(debugDefer) newPeriod=\(String(describing: newPeriodRange)) shapePrefix=\(question.hasPrefix("那"))")
        }
        #endif
        let accountResolution = accountMatch(
            in: question,
            categories: categories,
            accounts: accounts
        )
        let hasSwitchPrefix = ["只看", "仅看", "换成", "改看", "改成", "只要"]
            .contains(where: question.hasPrefix)
        let hasFollowUpShape = question.hasPrefix("那") || question.hasSuffix("呢")
            || question.hasSuffix("呢？") || question.hasSuffix("呢?")
            || hasSwitchPrefix
            || categoryBreakdownRequested
            || detailRequested
            || referential
            || (
                newPeriodRange != nil
                    && question.count <= 24
                    && isSlotOnlyFollowUp(
                        question,
                        categories: categories,
                        accounts: accounts,
                        accountResolution: accountResolution
                    )
            )
        guard hasFollowUpShape else {
            return nil
        }
        if newPeriodRange != nil,
           !detailRequested,
           !isSlotOnlyFollowUp(
               question,
               categories: categories,
               accounts: accounts,
               accountResolution: accountResolution
           ) {
            return nil
        }
        if case .invalid = topLimit {
            return clarification("单次查询数量需要在 1 到 10 笔之间，请调整后再问。")
        }
        guard !shouldDeferToNewIntent(question, context: context) else { return nil }
        if accountResolution.isAmbiguous { return nil }
        let requestedAccount = accountResolution.resolvedName

        let range: AgentDateRange?
        if let newPeriodRange {
            range = newPeriodRange
        } else if let start = context.start, let end = context.end {
            range = AgentDateRange(start: start, end: end)
        } else {
            range = nil
        }
        let explicitKind = kind(in: question)
        let requestedKind = explicitKind ?? context.kind
        let followUpCategory = category(
            in: question,
            categories: categories,
            preferredKind: requestedKind
        )
        if requestsTop(question),
           !categoryBreakdownRequested,
           let range {
            let operation = topFollowUpOperation(
                question: question,
                context: context,
                range: range,
                requestedKind: requestedKind,
                limit: topLimit,
                category: followUpCategory,
                resolvedAccount: requestedAccount,
                accounts: accounts
            )
            return AssistantIntentEnvelope(operations: [operation])
        }

        if detailRequested,
           !categoryBreakdownRequested,
           let detail = detailFollowUpOperation(
               context: context,
               range: range,
               requestedKind: requestedKind,
               category: followUpCategory,
               account: requestedAccount
           ) {
            return AssistantIntentEnvelope(operations: [detail])
        }

        // 纯指代追问（“这笔钱呢”“刚才那些呢”）：没有引入新类型/时间/分类/账户等条件时，
        // 默认继承上一轮查询条件并展开为逐笔明细。
        if referential,
           !categoryBreakdownRequested,
           explicitKind == nil,
           newPeriodRange == nil,
           followUpCategory == nil,
           requestedAccount == nil,
           taggedValue(in: question, labels: ["标签", "按标签"]) == nil,
           merchantValue(in: question) == nil,
           topLimit.value == nil,
           let detail = detailFollowUpOperation(
               context: context,
               range: range,
               requestedKind: requestedKind,
               category: followUpCategory,
               account: requestedAccount
           ) {
            return AssistantIntentEnvelope(operations: [detail])
        }

        if let source = context.sourceOperation,
           source.type == "query_transactions" || source.type == "query_monthly_trend" {
            return transitiveFilterFollowUp(
                question,
                source: source,
                newRange: newPeriodRange,
                categoryBreakdownRequested: categoryBreakdownRequested,
                categories: categories,
                resolvedAccount: requestedAccount,
                accounts: accounts
            )
        }

        let hasKindOrRangeChange = explicitKind != nil || newPeriodRange != nil
        let requestsCategoryBreakdown = requestsCategoryBreakdown(question)
        if let followUpCategory, let range, context.operationType != "query_categories" {
            var operation = context.sourceOperation
                ?? AssistantOperationDTO(type: "query_categories")
            operation.type = "query_categories"
            applyRange(range, to: &operation)
            operation.kind = categoryKind(requestedKind)
            operation.limit = nil
            operation.category = followUpCategory
            if let requestedAccount {
                operation.account = requestedAccount
            }
            return AssistantIntentEnvelope(operations: [operation])
        }
        if requestsCategoryBreakdown,
           context.operationType != "query_categories" {
            guard let range else { return nil }
            var operation = context.sourceOperation
                ?? AssistantOperationDTO(type: "query_categories")
            operation.type = "query_categories"
            applyRange(range, to: &operation)
            operation.kind = categoryKind(requestedKind)
            operation.limit = nil
            if let requestedAccount {
                operation.account = requestedAccount
            }
            return AssistantIntentEnvelope(operations: [operation])
        }
        if question.contains("预算") {
            if let range {
                return AssistantIntentEnvelope(operations: [
                    AssistantOperationDTO(type: "query_budget",
                                          month: String(range.start.prefix(7))),
                ])
            }
            if let month = context.month {
                return AssistantIntentEnvelope(operations: [
                    AssistantOperationDTO(type: "query_budget", month: month),
                ])
            }
            return nil
        }
        if requestedAccount == nil,
           question.contains("账户") || question.contains("资产") {
            return AssistantIntentEnvelope(operations: [
                AssistantOperationDTO(type: "list_accounts"),
            ])
        }
        if question.contains("最近"), newPeriodRange == nil {
            return AssistantIntentEnvelope(operations: [
                AssistantOperationDTO(type: "list_recent", limit: context.limit ?? 10),
            ])
        }

        switch context.operationType {
        case "query_budget":
            if explicitKind != nil, let range {
                return envelope("query_summary", range: range,
                                kind: summaryKind(requestedKind), limit: nil)
            }
            if let newPeriodRange {
                return AssistantIntentEnvelope(operations: [
                    AssistantOperationDTO(
                        type: "query_budget",
                        month: String(newPeriodRange.start.prefix(7))
                    ),
                ])
            }
        case "query_categories":
            var operation = context.sourceOperation
                ?? AssistantOperationDTO(type: "query_categories")
            operation.type = "query_categories"
            applyRange(range, to: &operation)
            operation.kind = categoryKind(requestedKind)
            operation.limit = nil
            if let explicitKind, explicitKind != context.kind {
                operation.category = nil
            }
            let requestedCategory = category(
                in: question,
                categories: categories,
                preferredKind: operation.kind
            )
            let requestedTag = taggedValue(in: question, labels: ["标签", "按标签"])
            let requestedMerchant = merchantValue(in: question)
            if let requestedCategory { operation.category = requestedCategory }
            if let requestedAccount { operation.account = requestedAccount }
            if let requestedTag { operation.tag = requestedTag }
            if let requestedMerchant { operation.merchant = requestedMerchant }
            guard hasKindOrRangeChange || requestedCategory != nil || requestedAccount != nil
                    || requestedTag != nil || requestedMerchant != nil
                    || requestsCategoryBreakdown else {
                return nil
            }
            return AssistantIntentEnvelope(operations: [operation])
        case "query_top":
            let requestedLimit = topLimit.value
            guard hasKindOrRangeChange || requestedLimit != nil
                    || requestedAccount != nil else { return nil }
            guard let range else { return nil }
            var operation = context.sourceOperation
                ?? AssistantOperationDTO(type: "query_top")
            if let requestedAccount {
                operation.type = "query_transactions"
                operation.sort = operation.sort ?? "amount_desc"
                operation.account = requestedAccount
            } else {
                operation.type = "query_top"
            }
            applyRange(range, to: &operation)
            operation.kind = summaryKind(requestedKind) == "income" ? "income" : "expense"
            operation.limit = requestedLimit ?? normalizedTopLimit(context.limit)
            return AssistantIntentEnvelope(operations: [operation])
        case "list_recent":
            if let requestedAccount {
                var operation = context.sourceOperation
                    ?? AssistantOperationDTO(type: "query_transactions")
                operation.type = "query_transactions"
                operation.kind = summaryKind(requestedKind)
                operation.account = requestedAccount
                applyRange(range, to: &operation)
                return AssistantIntentEnvelope(operations: [operation])
            }
            if let newPeriodRange {
                return envelope("query_summary", range: newPeriodRange,
                                kind: summaryKind(requestedKind), limit: nil)
            }
            if question.contains("收入") || question.contains("支出")
                || question.contains("开销") || question.contains("分类") {
                guard let range else { return nil }
                return envelope("query_summary", range: range,
                                kind: summaryKind(requestedKind), limit: nil)
            }
            return nil
        default:
            if let requestedAccount {
                var operation = context.sourceOperation
                    ?? AssistantOperationDTO(type: "query_transactions")
                operation.type = "query_transactions"
                operation.kind = summaryKind(requestedKind)
                operation.account = requestedAccount
                applyRange(range, to: &operation)
                return AssistantIntentEnvelope(operations: [operation])
            }
            guard hasKindOrRangeChange else { return nil }
            guard let range else { return nil }
            return envelope("query_summary", range: range,
                            kind: summaryKind(requestedKind), limit: nil)
        }
        return nil
    }

    private static func transitiveFilterFollowUp(
        _ question: String,
        source: AssistantOperationDTO,
        newRange: AgentDateRange?,
        categoryBreakdownRequested: Bool,
        categories: [Category],
        resolvedAccount: String?,
        accounts: [Account]
    ) -> AssistantIntentEnvelope? {
        var operation = source
        let explicitKind = kind(in: question)
        let resolvedCategory = category(
            in: question,
            categories: categories,
            preferredKind: explicitKind ?? source.kind
        )
        let resolvedTag = taggedValue(in: question, labels: ["标签", "按标签"])
        let resolvedMerchant = merchantValue(in: question)

        if source.type == "query_monthly_trend", explicitKind == "both" {
            guard !hasStoredFilters(source),
                  resolvedCategory == nil, resolvedAccount == nil,
                  resolvedTag == nil, resolvedMerchant == nil else {
                return nil
            }
            var base = source
            applyRange(newRange, to: &base)
            var expense = base
            expense.kind = "expense"
            var income = base
            income.kind = "income"
            return AssistantIntentEnvelope(operations: [expense, income])
        }

        if let explicitKind {
            operation.kind = explicitKind
        }
        if (source.type == "query_transactions" || source.type == "query_monthly_trend"),
           categoryBreakdownRequested,
           resolvedCategory == nil,
           resolvedAccount == nil,
           resolvedTag == nil,
           resolvedMerchant == nil {
            let inheritedKind: String
            if let explicitKind {
                inheritedKind = explicitKind
            } else if source.kind == "income" {
                inheritedKind = "income"
            } else if let rawCategory = source.category,
                      let matched = categories.first(where: { $0.name == rawCategory }),
                      matched.type == .income {
                inheritedKind = "income"
            } else {
                inheritedKind = "expense"
            }
            var categoryOperation = AssistantOperationDTO(
                type: "query_categories",
                period: source.period,
                start: source.start,
                end: source.end,
                kind: inheritedKind,
                query: source.query,
                tag: source.tag,
                minAmount: source.minAmount,
                maxAmount: source.maxAmount,
                category: source.category,
                account: source.account,
                merchant: source.merchant
            )
            if let newRange {
                categoryOperation.period = nil
                categoryOperation.start = newRange.start
                categoryOperation.end = newRange.end
            }
            return AssistantIntentEnvelope(operations: [categoryOperation])
        }

        applyRange(newRange, to: &operation)
        if let resolvedCategory {
            operation.category = resolvedCategory
        } else if explicitKind != nil, explicitKind != source.kind {
            operation.category = nil
        }
        if let resolvedAccount {
            operation.account = resolvedAccount
        }
        if let resolvedTag {
            operation.tag = resolvedTag
        }
        if let resolvedMerchant {
            operation.merchant = resolvedMerchant
        }

        let hasFilterChange = resolvedCategory != nil || resolvedAccount != nil
            || resolvedTag != nil || resolvedMerchant != nil
        guard explicitKind != nil || newRange != nil || hasFilterChange else { return nil }
        return AssistantIntentEnvelope(operations: [operation])
    }

    private static func shouldDeferToNewIntent(
        _ question: String,
        context: AssistantQueryContext
    ) -> Bool {
        let withoutDates = question
            .replacingOccurrences(
                of: #"\d{4}-\d{2}(?:-\d{2})?"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?:\d{4}\s*年\s*)?(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月\s*(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[日号]"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?:上上?个月|上?月|这个月|本月|今年|去年)?\s*(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[号日]"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?:(?:今年|本年|去年|明年)\s*|\d{4}\s*年\s*)?(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月(?:份)?"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?:上上?个月|上?月|这个月|本月|下下?个月|下下?月|下个月|下月)"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?:最近|近)\s*(?:\d+|[一二三四五六七八九十两]+)\s*(?:个)?(?:天|周|月|年)"#,
                with: "",
                options: .regularExpression
            )
        let withoutLimitSlots = withoutDates
            .replacingOccurrences(
                of: #"(?i)(?:前|top)\s*(?:\d+|[零〇一二两三四五六七八九十百千万]+)\s*(?:笔|条|项|个(?!\s*(?:月|周|天|年|星期)))"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?i)top\s*(?:\d+|[零〇一二两三四五六七八九十百千万]+)"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?:\d+|[零〇一二两三四五六七八九十百千万]+)\s*(?:笔|条|项|个(?!\s*(?:月|周|天|年|星期)))"#,
                with: "",
                options: .regularExpression
            )
        if withoutLimitSlots.range(
            of: #"\d+(?:\.\d{1,2})?"#,
            options: .regularExpression
        ) != nil {
            #if DEBUG
            if question.contains("买") { print("DBG defer=numeric cleaned=\(withoutLimitSlots)") }
            #endif
            return true
        }
        if AssistantChineseNumberParser.containsLedgerAmount(in: question) {
            #if DEBUG
            if question.contains("买") { print("DBG defer=ledgerAmount") }
            #endif
            return true
        }

        let definitional = [
            "是什么", "什么是", "什么意思", "含义", "定义", "概念", "原理", "怎么算",
        ]
        if definitional.contains(where: question.contains) {
            #if DEBUG
            if question.contains("买") { print("DBG defer=definitional matched=\(definitional.filter { question.contains($0) })") }
            #endif
            return true
        }
        if ["消费税", "增值税", "所得税", "复利", "利率"].contains(where: question.contains) {
            #if DEBUG
            if question.contains("买") { print("DBG defer=tax") }
            #endif
            return true
        }

        let completeIntent = [
            "为什么", "原因", "建议", "方案", "怎么办", "怎么样", "怎么省", "如何省",
            "哪里能省", "对比", "比较", "相比", "排行", "最低", "最小", "哪笔",
            "有哪些",
        ]
        if completeIntent.contains(where: question.contains) {
            #if DEBUG
            if question.contains("买") { print("DBG defer=completeIntent matched=\(completeIntent.filter { question.contains($0) })") }
            #endif
            return true
        }
        let topDependentIntent = ["最高", "最大", "一笔"]
        if topDependentIntent.contains(where: question.contains), !requestsTop(question) {
            #if DEBUG
            if question.contains("买") { print("DBG defer=topDependent matched=\(topDependentIntent.filter { question.contains($0) })") }
            #endif
            return true
        }
        if ["怎么", "如何", "帮我"].contains(where: question.contains) {
            #if DEBUG
            if question.contains("买") { print("DBG defer=how") }
            #endif
            return true
        }

        let writeCues = [
            "记一笔", "记一下", "记账", "新增交易", "新增一笔", "删除", "删掉", "修改",
            "设为", "设成", "设置预算", "调整预算", "入账",
        ]
        if writeCues.contains(where: question.contains) {
            #if DEBUG
            if question.contains("买") { print("DBG defer=write matched=\(writeCues.filter { question.contains($0) })") }
            #endif
            return true
        }

        let trendCues = ["趋势", "走势", "逐月", "每月", "变化"]
        if context.operationType != "query_monthly_trend",
           trendCues.contains(where: question.contains) {
            #if DEBUG
            if question.contains("买") { print("DBG defer=trend matched=\(trendCues.filter { question.contains($0) })") }
            #endif
            return true
        }
        return false
    }

    private enum TopLimitSelection {
        case unspecified
        case valid(Int)
        case invalid

        var value: Int? {
            if case .valid(let value) = self {
                return value
            }
            return nil
        }
    }

    private static func requestsTop(_ question: String) -> Bool {
        let lowered = question.lowercased()
        return lowered.contains("top")
            || ["大额", "最贵", "最高", "最大", "花得最多", "花最多"]
                .contains(where: question.contains)
    }

    private static func topFollowUpOperation(
        question: String,
        context: AssistantQueryContext,
        range: AgentDateRange,
        requestedKind: String?,
        limit: TopLimitSelection,
        category: String?,
        resolvedAccount: String?,
        accounts: [Account]
    ) -> AssistantOperationDTO {
        var operation = context.sourceOperation
            ?? AssistantOperationDTO(type: "query_top")
        operation.type = "query_top"
        applyRange(range, to: &operation)
        operation.kind = summaryKind(requestedKind) == "income" ? "income" : "expense"
        operation.limit = limit.value ?? normalizedTopLimit(context.limit)

        let explicitKind = kind(in: question)
        if let explicitKind, explicitKind != context.kind {
            operation.category = nil
        }
        if let category {
            operation.category = category
        }
        if let resolvedAccount {
            operation.account = resolvedAccount
        }
        if let tag = taggedValue(in: question, labels: ["标签", "按标签"]) {
            operation.tag = tag
        }
        if let merchant = merchantValue(in: question) {
            operation.merchant = merchant
        }
        return operation
    }

    private static func normalizedTopLimit(_ raw: Int?) -> Int {
        guard let raw, (1...10).contains(raw) else { return 5 }
        return raw
    }

    private static func limitSelection(in question: String) -> TopLimitSelection {
        let number = #"\d+(?:\.\d+)?|[零〇一二两三四五六七八九十百千万]+"#
        let unit = #"(?:笔|条|项|个(?!\s*(?:月|周|天|年|星期)))"#
        let patterns = [
            "(?i)(?:前|top)\\s*(" + number + ")\\s*" + unit,
            "(?i)(?:前|top)\\s*(" + number + ")(?=\\s*(?:呢|吧|$|[，,。？?]))",
            "(?i)top\\s*(" + number + ")(?=\\s|呢|$|[，,。？?])",
            "(" + number + ")\\s*" + unit,
        ]
        for pattern in patterns {
            guard let raw = firstGroup(pattern, in: question) else { continue }
            if let value = integerLimit(raw), (1...10).contains(value) {
                return .valid(value)
            }
            return .invalid
        }
        return .unspecified
    }

    private static func integerLimit(_ raw: String) -> Int? {
        if let value = Int(raw) {
            return value
        }
        if Double(raw) != nil {
            return nil
        }
        guard let value = AssistantChineseNumberParser.integer(raw),
              value.isFinite,
              value.rounded() == value,
              value <= Double(Int.max) else {
            return nil
        }
        return Int(value)
    }

    private static func hasStoredFilters(_ operation: AssistantOperationDTO) -> Bool {
        operation.category != nil || operation.account != nil || operation.tag != nil
            || operation.merchant != nil || operation.query != nil
            || operation.minAmount != nil || operation.maxAmount != nil
    }

    private static func requestsCategoryBreakdown(_ question: String) -> Bool {
        question.contains("分类") || question.contains("类别")
            || ["钱去哪", "去哪了", "花哪", "花在哪", "消费都去哪", "支出都去哪"]
                .contains(where: question.contains)
    }

    /// 指代上一轮结果的通用标记词（不枚举具体问法，只识别“指回上一轮”的语言信号）。
    private static func containsReferentialReference(_ question: String) -> Bool {
        let cues = [
            "这笔", "那笔", "这些", "那些", "刚才", "上面的", "上面那",
            "前面那", "刚才那", "它们", "这一笔", "那一笔",
        ]
        return cues.contains(where: question.contains)
    }

    /// 模型意图解析失败且存在上一轮只读上下文时的确定性退路：
    /// 若本轮带有指代或明细信号，就按上一轮范围列出逐笔明细，避免直接答不上来。
    static func failedModelFallback(
        question rawQuestion: String,
        context: AssistantQueryContext
    ) -> AssistantIntentEnvelope? {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return nil }
        guard requestsSpendDetail(question) || containsReferentialReference(question) else {
            return nil
        }
        let range: AgentDateRange?
        if let start = context.start, let end = context.end {
            range = AgentDateRange(start: start, end: end)
        } else {
            range = nil
        }
        guard let operation = detailFollowUpOperation(
            context: context,
            range: range,
            requestedKind: kind(in: question) ?? context.kind,
            category: category(
                in: question,
                categories: [],
                preferredKind: kind(in: question) ?? context.kind
            ),
            account: nil
        ) else { return nil }
        return AssistantIntentEnvelope(operations: [operation])
    }

    /// “这笔钱用来干嘛了”“具体买了什么”“看下明细”等指向上一轮收支总额的明细追问。
    /// 只收录不含“怎么 / 如何 / 帮我 / 是什么 / 有哪些”等新意图标记的说法，
    /// 避免与 shouldDeferToNewIntent 冲突。
    private static func requestsSpendDetail(_ question: String) -> Bool {
        let cues = [
            "用来干嘛", "干嘛用的", "干嘛用", "干嘛了", "干了什么", "干了啥",
            "干了些什么", "干了些啥", "干什么了", "做什么了", "用来做什么",
            "做什么用", "做什么的", "买了什么", "买的什么", "买什么了",
            "买些什么", "买了些啥", "买啥了", "买了啥", "买的啥", "都买了什么",
            "买些什么东西", "花在什么", "花在啥", "花在了什么", "花到哪",
            "花到哪里", "什么用途", "具体用途", "用途", "明细", "具体内容",
            "什么内容", "哪些内容", "消费内容", "消费明细", "支出明细",
            "收入明细", "哪几项", "哪几样", "啥东西", "什么项目", "消费了啥",
            "都是啥", "都花到哪",
        ]
        let matched = cues.filter { question.contains($0) }
        #if DEBUG
        if question.contains("买") {
            print("DBG spendCues direct=\(question.contains("买了什么")) matched=\(matched) count=\(cues.count) hasCue=\(cues.contains("买了什么"))")
        }
        #endif
        return !matched.isEmpty
    }

    /// 把“这笔钱……”的指代转成同一时间范围与类型下的逐笔明细查询。
    private static func detailFollowUpOperation(
        context: AssistantQueryContext,
        range: AgentDateRange?,
        requestedKind: String?,
        category: String?,
        account: String?
    ) -> AssistantOperationDTO? {
        let supported: Set<String> = [
            "query_summary", "query_categories", "query_top", "query_transactions",
            "query_monthly_trend", "search_transactions", "list_recent",
        ]
        guard supported.contains(context.operationType) else { return nil }
        let source = context.sourceOperation
        let normalizedKind: String
        switch requestedKind?.lowercased() {
        case "expense": normalizedKind = "expense"
        case "income": normalizedKind = "income"
        case "transfer": normalizedKind = "transfer"
        case "both", "all", "summary": normalizedKind = "all"
        default: normalizedKind = "expense"
        }
        let limit = min(max(context.limit ?? 20, 1), 20)
        let sort = source?.sort == "amount_desc" ? "amount_desc" : "date_desc"
        return AssistantOperationDTO(
            type: "query_transactions",
            period: nil,
            start: range?.start,
            end: range?.end,
            kind: normalizedKind,
            limit: limit,
            query: source?.query,
            tag: source?.tag,
            minAmount: source?.minAmount,
            maxAmount: source?.maxAmount,
            sort: sort,
            category: category ?? source?.category,
            account: account ?? source?.account,
            merchant: source?.merchant
        )
    }

    private static func isSlotOnlyFollowUp(
        _ question: String,
        categories: [Category],
        accounts: [Account],
        accountResolution: AccountFollowUpResolution
    ) -> Bool {
        var residual = question
        let patterns = [
            #"\d{4}-\d{2}(?:-\d{2})?"#,
            #"(?:最近|近)\s*(?:\d+|[一二三四五六七八九十两]+)\s*(?:个)?(?:天|周|月|年)"#,
            #"(?:\d{4}\s*年\s*)?(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月\s*(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[日号]"#,
            #"(?:(?:今年|本年|去年|明年)\s*|\d{4}\s*年\s*)?(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月(?:份)?"#,
            #"(?:上上?个月|上?月|这个月|本月|今年|去年)?\s*(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[号日]"#,
            #"(?:前\s*)?(?:\d+|[一二两三四五六七八九十]+)\s*(?:笔|条|个|项)"#,
        ]
        for pattern in patterns {
            residual = residual.replacingOccurrences(
                of: pattern,
                with: "",
                options: .regularExpression
            )
        }

        let categoryTerms = categoryAliases.flatMap { entry in
            [entry.0] + entry.1
        }
        var removable = [
            "下下个月", "下下月", "上上个月", "上上月", "上个月", "这个月", "本月",
            "上周", "本周", "这周", "今天", "今日", "昨天", "昨日", "上月",
            "下个月", "下月", "今年", "本年", "去年", "明年",
            "那", "呢", "吗", "只看", "仅看", "换成", "改看", "改成", "只要",
            "收入", "进账", "支出", "开销", "花费", "消费", "花销", "收支",
            "分类", "类别", "大额", "top", "TOP", "Top", "最贵", "最高", "最低",
            "最大", "最小", "预算", "账户", "资产", "标签", "商户", "商家",
            "钱去哪", "去哪了", "花在哪", "消费都去哪", "支出都去哪", "花哪",
            "交易方", "商品名", "按", "和", "与", "的", "里", "中", "都", "了",
            "多少钱", "多少", "几笔", "一共", "总共", "合计", "钱",
            "有", "是", "在", "用", "用了", "花了", "花在", "吧", "啊", "呀",
            "？", "?", "，", ",", "。", "!", "！",
        ]
        removable.append(contentsOf: categoryTerms)
        removable.append(contentsOf: accounts.map(\.name))
        for token in removable.sorted(by: { $0.count > $1.count }) where !token.isEmpty {
            residual = residual.replacingOccurrences(of: token, with: "")
        }
        if residual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return accountResolution.isRecognizedSlot
    }

    private static func applyRange(_ range: AgentDateRange?, to operation: inout AssistantOperationDTO) {
        guard let range else { return }
        operation.period = nil
        operation.start = range.start
        operation.end = range.end
    }

    private static func category(
        in question: String,
        categories: [Category],
        preferredKind: String?
    ) -> String? {
        let normalizedQuestion = normalized(question)
        let preferredType = LedgerEntityResolver.txType(preferredKind) ?? .expense
        let ordered = categories.sorted {
            normalized($0.name).count > normalized($1.name).count
        }
        let nameMatches = ordered.filter { item in
            let name = normalized(item.name)
            return name.count >= 2 && normalizedQuestion.contains(name)
        }
        if !nameMatches.isEmpty {
            let preferred = nameMatches.filter { $0.type == preferredType }
            let scoped = preferred.isEmpty ? nameMatches : preferred
            return scoped.count == 1 ? scoped[0].name : nil
        }

        for (canonical, aliases) in categoryAliases {
            guard aliases.contains(where: question.contains) else { continue }
            let matching = categories.filter {
                $0.type == preferredType && normalized($0.name) == normalized(canonical)
            }
            if matching.count == 1 { return matching[0].name }
            if categories.isEmpty { return canonical }
            return nil
        }
        return nil
    }

    private enum AccountFollowUpResolution {
        case absent
        case resolved(String)
        case ambiguous
        case unresolved

        var resolvedName: String? {
            if case .resolved(let name) = self { return name }
            return nil
        }

        var isAmbiguous: Bool {
            if case .ambiguous = self { return true }
            return false
        }

        var isRecognizedSlot: Bool {
            switch self {
            case .resolved, .ambiguous: return true
            case .absent, .unresolved: return false
            }
        }
    }

    private static func accountMatch(
        in question: String,
        categories: [Category],
        accounts: [Account]
    ) -> AccountFollowUpResolution {
        let residual = accountResidual(in: question, categories: categories)
        guard !residual.isEmpty else { return .absent }
        let variants = accountCandidateVariants(residual)
        for variant in variants {
            if let exact = exactAccountMatch(variant, accounts: accounts) {
                return exact
            }
        }

        let candidates = variants.flatMap { variant in
            [variant] + accountAliasExpansions(variant)
        }
        let matches = collectAccountMatches(candidates, accounts: accounts)
        if matches.count == 1, let account = matches.values.first {
            return .resolved(account.name)
        }
        if matches.count > 1 {
            return .ambiguous
        }

        let segments = residual
            .components(separatedBy: CharacterSet(charactersIn: "和与跟及、,/或"))
            .map {
                $0.trimmingCharacters(
                    in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
                )
            }
            .filter { !$0.isEmpty }
        guard segments.count > 1 else { return .unresolved }

        var segmentMatches: [String: Account] = [:]
        for segment in segments {
            let segmentVariants = accountCandidateVariants(segment)
            for variant in segmentVariants {
                if let exact = exactAccountMatch(variant, accounts: accounts) {
                    switch exact {
                    case .resolved(let name):
                        guard let account = accounts.first(where: { $0.name == name }) else {
                            return .unresolved
                        }
                        segmentMatches[account.id] = account
                    case .ambiguous:
                        return .ambiguous
                    case .absent, .unresolved:
                        return .unresolved
                    }
                }
            }
            let candidates = segmentVariants.flatMap { variant in
                [variant] + accountAliasExpansions(variant)
            }
            let local = collectAccountMatches(candidates, accounts: accounts)
            guard !local.isEmpty else { return .unresolved }
            segmentMatches.merge(local) { current, _ in current }
        }
        if segmentMatches.count == 1, let account = segmentMatches.values.first {
            return .resolved(account.name)
        }
        return segmentMatches.count > 1 ? .ambiguous : .unresolved
    }

    private static func accountResidual(
        in question: String,
        categories: [Category]
    ) -> String {
        var residual = question
        let patterns = [
            #"\d{4}-\d{2}(?:-\d{2})?"#,
            #"(?:最近|近)\s*(?:\d+|[一二三四五六七八九十两]+)\s*(?:个)?(?:天|周|月|年)"#,
            #"(?:\d{4}\s*年\s*)?(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月\s*(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[日号]"#,
            #"(?:(?:今年|本年|去年|明年)\s*|\d{4}\s*年\s*)?(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月(?:份)?"#,
            #"(?:上上?个月|上?月|这个月|本月|今年|去年)?\s*(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[号日]"#,
            #"(?i)(?:前|top)\s*(?:\d+(?:\.\d+)?|[零〇一二两三四五六七八九十百千万]+)\s*(?:笔|条|个|项)"#,
            #"(?i)top\s*(?:\d+|[零〇一二两三四五六七八九十百千万]+)"#,
            #"(?:前\s*)?(?:\d+(?:\.\d+)?|[一二两三四五六七八九十]+)\s*(?:笔|条|个|项)"#,
        ]
        for pattern in patterns {
            residual = residual.replacingOccurrences(
                of: pattern,
                with: "",
                options: .regularExpression
            )
        }

        let categoryTerms = categoryAliases.flatMap { entry in
            [entry.0] + entry.1
        } + categories.map(\.name)
        var removable = [
            "下下个月", "下下月", "上上个月", "上上月", "上个月", "这个月", "本月",
            "上周", "本周", "这周", "今天", "今日", "昨天", "昨日", "上月",
            "下个月", "下月", "今年", "本年", "去年", "明年", "最近",
            "那", "呢", "吗", "吧", "啊", "呀",
            "只看", "仅看", "换成", "改看", "改成", "只要",
            "收入", "进账", "工资", "到账", "支出", "开销", "花费", "消费", "花销", "收支",
            "分类", "类别", "大额", "top", "TOP", "Top", "最贵", "最高", "最低",
            "最大", "最小", "预算", "账户", "资产", "标签", "商户", "商家",
            "钱去哪", "去哪了", "花在哪", "消费都去哪", "支出都去哪", "花哪",
            "交易方", "商品名", "按标签", "按商户",
            "看看", "看一下", "查看", "查一下", "查询", "列出", "显示",
            "记录", "交易", "明细", "账单", "情况",
            "多少钱", "多少", "几笔", "一共", "总共", "合计", "钱",
            "？", "?", "，", ",", "。", "!", "！",
        ]
        removable.append(contentsOf: categoryTerms)
        for token in removable.sorted(by: { $0.count > $1.count }) where !token.isEmpty {
            residual = residual.replacingOccurrences(of: token, with: "")
        }
        return residual.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        )
    }

    private static func accountCandidateVariants(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        )
        guard !trimmed.isEmpty else { return [] }

        var variants = [trimmed]
        var value = trimmed
        let leading = [
            "付款方式是", "付款方式为", "付款方式", "账户是", "账户为", "账户",
            "看一下", "查一下", "查看", "查询", "看看", "显示", "列出",
            "只看", "仅看", "使用", "通过", "从", "用", "走", "刷", "在", "按",
        ]
        var changed = true
        while changed {
            changed = false
            for token in leading where value.hasPrefix(token) {
                value.removeFirst(token.count)
                changed = true
                break
            }
        }
        if !value.isEmpty, !variants.contains(value) {
            variants.append(value)
        }

        let trailing = [
            "的记录里", "的记录", "的交易", "付款方式", "账户",
            "交易", "记录", "明细", "账单", "情况",
            "付款", "支付", "付", "里", "中", "上", "的",
        ]
        changed = true
        while changed {
            changed = false
            for token in trailing where value.hasSuffix(token) {
                value.removeLast(token.count)
                changed = true
                break
            }
        }
        if !value.isEmpty, !variants.contains(value) {
            variants.append(value)
        }
        return variants
    }

    private static func exactAccountMatch(
        _ raw: String,
        accounts: [Account]
    ) -> AccountFollowUpResolution? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let query = normalized(trimmed)

        let rawIDs = accounts.filter { $0.id == trimmed }
        if !rawIDs.isEmpty {
            return accountResolution(from: rawIDs)
        }
        let normalizedIDs = accounts.filter { normalized($0.id) == query }
        if !normalizedIDs.isEmpty {
            return accountResolution(from: normalizedIDs)
        }
        let names = accounts.filter { normalized($0.name) == query }
        if !names.isEmpty {
            return accountResolution(from: names)
        }
        return nil
    }

    private static func accountResolution(
        from accounts: [Account]
    ) -> AccountFollowUpResolution {
        let unique = Dictionary(grouping: accounts, by: \.id)
            .compactMapValues { $0.first }
        if unique.count == 1, let account = unique.values.first {
            return .resolved(account.name)
        }
        return unique.count > 1 ? .ambiguous : .unresolved
    }

    private static func collectAccountMatches(
        _ candidates: [String],
        accounts: [Account]
    ) -> [String: Account] {
        var matches: [String: Account] = [:]
        for candidate in candidates {
            switch LedgerEntityResolver.matchAccount(candidate, accounts: accounts) {
            case .resolved(let account):
                matches[account.id] = account
            case .ambiguous(let candidates):
                for account in candidates {
                    matches[account.id] = account
                }
            case .notFound:
                break
            }
        }
        return matches
    }

    private static func accountAliasExpansions(_ raw: String) -> [String] {
        let value = normalized(raw)
        var expansions: [String] = []
        for group in accountAliasGroups where group.aliases.contains(where: {
            normalized($0) == value
        }) {
            expansions.append(group.canonical)
        }
        for mapping in bankAbbreviations where value.contains(mapping.abbreviation) {
            expansions.append(
                value.replacingOccurrences(
                    of: mapping.abbreviation,
                    with: mapping.fullName
                )
            )
        }
        var seen = Set<String>()
        return expansions.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func taggedValue(in question: String, labels: [String]) -> String? {
        for label in labels {
            let pattern = "(?:" + escaped(label) + ")\\s*(?:是|为|[:：])?\\s*([^\\s，,。？?]{1,20})"
            if let value = firstGroup(pattern, in: question) {
                return trimConnectorSuffix(value)
            }
        }
        return nil
    }

    private static func merchantValue(in question: String) -> String? {
        let labels = ["商户", "商家", "交易方", "商品名", "按商户"]
        for label in labels {
            let pattern = "(?:" + escaped(label) + ")\\s*(?:是|为|[:：])?\\s*([^\\s，,。？?]{1,24})"
            if let value = firstGroup(pattern, in: question) {
                return trimConnectorSuffix(value)
            }
        }
        return nil
    }

    private static let categoryAliases: [(String, [String])] = [
        ("餐饮", ["吃饭", "早饭", "午餐", "午饭", "晚餐", "晚饭", "外卖", "咖啡", "奶茶"]),
        ("交通", ["打车", "地铁", "公交", "加油", "停车", "通勤"]),
        ("购物", ["网购", "超市", "商场", "淘宝", "京东", "拼多多"]),
        ("居住", ["房租", "水电", "物业", "燃气"]),
        ("娱乐", ["电影", "游戏", "旅游", "会员"]),
        ("医疗", ["看病", "买药", "医院"]),
        ("教育", ["学费", "课程", "书籍"]),
    ]

    private static let accountAliasGroups: [(canonical: String, aliases: [String])] = [
        ("微信", ["微信支付", "微信钱包", "wechat", "wechatpay"]),
        ("支付宝", ["alipay"]),
        ("现金", ["cash"]),
    ]

    private static let bankAbbreviations: [(abbreviation: String, fullName: String)] = [
        ("招行", "招商银行"),
        ("工行", "工商银行"),
        ("建行", "建设银行"),
        ("农行", "农业银行"),
        ("中行", "中国银行"),
        ("交行", "交通银行"),
        ("邮储银行", "邮政储蓄银行"),
        ("邮储", "邮政储蓄银行"),
    ]

    private static func firstGroup(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let source = text as NSString
        guard let match = regex.firstMatch(
            in: text,
            range: NSRange(location: 0, length: source.length)
        ), match.numberOfRanges > 1 else {
            return nil
        }
        let range = match.range(at: 1)
        guard range.location != NSNotFound else { return nil }
        return source.substring(with: range)
    }

    private static func trimConnectorSuffix(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = value.last, ["呢", "吗", "的"].contains(String(last)) {
            value.removeLast()
        }
        return value.isEmpty ? nil : value
    }

    private static func normalized(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "zh_CN")
            )
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
    }

    private static func escaped(_ raw: String) -> String {
        NSRegularExpression.escapedPattern(for: raw)
    }

    private static func envelope(_ type: String,
                                 range: AgentDateRange,
                                 kind: String?,
                                 limit: Int?) -> AssistantIntentEnvelope {
        AssistantIntentEnvelope(operations: [
            AssistantOperationDTO(
                type: type,
                start: range.start,
                end: range.end,
                kind: kind,
                limit: limit
            ),
        ])
    }

    private static func clarification(_ text: String) -> AssistantIntentEnvelope {
        AssistantIntentEnvelope(operations: [
            AssistantOperationDTO(type: "reply", text: text),
        ])
    }

    private static func kind(in question: String) -> String? {
        let income = ["收入", "进账", "工资", "到账"].contains(where: question.contains)
        let expense = ["支出", "开销", "花费", "消费", "花销"].contains(where: question.contains)
        if (income && expense) || question.contains("收支") { return "both" }
        if income && !expense { return "income" }
        if expense && !income { return "expense" }
        return nil
    }

    private static func summaryKind(_ raw: String?) -> String {
        switch raw {
        case "expense": return "expense"
        case "income": return "income"
        case "balance": return "balance"
        default: return "both"
        }
    }

    private static func categoryKind(_ raw: String?) -> String {
        raw == "income" ? "income" : "expense"
    }

}
