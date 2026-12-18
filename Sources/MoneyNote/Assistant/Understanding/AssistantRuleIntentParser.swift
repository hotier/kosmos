import Foundation

/// 高频、低歧义表达的确定性意图规则。
/// 规则命中时不调用模型；规则无法确认槽位时返回 nil，交给模型或澄清。
enum AssistantRuleIntentParser {
    private struct DateSelection {
        let period: String?
        let start: String?
        let end: String?
        let month: String?

        init(period: String? = nil, start: String? = nil, end: String? = nil, month: String? = nil) {
            self.period = period
            self.start = start
            self.end = end
            self.month = month
        }
    }

    private enum DateExtraction {
        case none
        case date(String)
        case invalid
    }

    static func parse(
        _ rawQuestion: String,
        now: Date = Date(),
        categories: [Category] = [],
        accounts: [Account] = []
    ) -> AssistantIntentEnvelope? {
        let question = rawQuestion
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .replacingOccurrences(
                of: #"(?<=\d),(?=\d{3}(?!\d))"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= 400 else { return nil }

        if let operation = parseSetBudget(question, now: now) {
            return AssistantIntentEnvelope(operations: [operation])
        }
        if let operation = parseDeleteByID(question) {
            return AssistantIntentEnvelope(operations: [operation])
        }
        if let operation = parseExplicitAdd(question, now: now, accounts: accounts) {
            return AssistantIntentEnvelope(operations: [operation])
        }
        if let operations = parseSavingsEffect(question, now: now) {
            return AssistantIntentEnvelope(operations: operations)
        }
        if let operations = parseSavingsAdvice(
            question,
            categories: categories,
            accounts: accounts,
            now: now
        ) {
            return AssistantIntentEnvelope(operations: operations)
        }
        if let operations = parseComparisonAnalysis(
            question,
            now: now,
            categories: categories,
            accounts: accounts
        ) {
            return AssistantIntentEnvelope(operations: operations)
        }
        if let operations = parseComparison(
            question,
            now: now,
            categories: categories,
            accounts: accounts
        ) {
            return AssistantIntentEnvelope(operations: operations)
        }
        if let operations = parseQuery(
            question,
            now: now,
            categories: categories,
            accounts: accounts
        ) {
            return AssistantIntentEnvelope(operations: operations)
        }
        if let operation = parseNaturalAdd(question, now: now, accounts: accounts) {
            return AssistantIntentEnvelope(operations: [operation])
        }
        if let unwrapped = stripFollowUpWrapper(question),
           let parsed = parse(
               unwrapped,
               now: now,
               categories: categories,
               accounts: accounts
           ) {
            return parsed
        }
        return nil
    }

    // MARK: - 查询

    private static func parseQuery(
        _ question: String,
        now: Date,
        categories: [Category],
        accounts: [Account]
    ) -> [AssistantOperationDTO]? {
        guard !needsModelForFilteredQuery(question, categories: categories, accounts: accounts) else {
            return nil
        }
        let analysisWords = [
            "为什么", "原因", "建议", "方案", "分析", "预测", "怎么省", "如何省",
            "哪里能省", "能否省", "优化", "对比", "比较", "相比",
        ]
        if analysisWords.contains(where: question.contains) { return nil }
        let selection = dateSelection(in: question, now: now)

        if isBudgetQuery(question) {
            let range = resolvedRange(selection, now: now)
            let month = selection?.month
                ?? range.map { String($0.start.prefix(7)) }
                ?? AppDate.monthString(now)
            var operation = AssistantOperationDTO(type: "query_budget", month: month)
            if let selection, selection.start == nil, selection.month == nil {
                operation.period = selection.period
            }
            return [operation]
        }

        if isListCategoriesQuery(question) {
            return [AssistantOperationDTO(type: "list_categories")]
        }

        if isListAccountsQuery(question) {
            return [AssistantOperationDTO(type: "list_accounts")]
        }

        if isRecentQuery(question) {
            return [
                AssistantOperationDTO(
                    type: "list_recent",
                    limit: limit(in: question, defaultLimit: 10, range: 1...30)
                ),
            ]
        }

        if let keyword = searchKeyword(in: question), !keyword.isEmpty {
            return [AssistantOperationDTO(type: "search_transactions", query: keyword)]
        }

        guard let selection else { return nil }
        let operations = dateSensitiveQueries(question, selection: selection, now: now)
        return operations.isEmpty ? nil : operations
    }

    private static func parseComparison(
        _ question: String,
        now: Date,
        categories: [Category],
        accounts: [Account]
    ) -> [AssistantOperationDTO]? {
        guard !needsModelForFilteredQuery(question, categories: categories, accounts: accounts) else {
            return nil
        }
        guard containsComparisonWord(question) else { return nil }
        let detected = detectedPeriods(in: question)
        guard detected.count >= 2 else { return nil }

        var operations: [AssistantOperationDTO] = []
        var contributingPeriods = 0
        for item in detected.prefix(2) {
            let selection = DateSelection(period: item.period)
            let part = dateSensitiveQueries(question, selection: selection, now: now)
            guard !part.isEmpty else { continue }
            contributingPeriods += 1
            operations.append(contentsOf: part)
            if operations.count >= AssistantIntentParser.maxOperations { break }
        }
        guard contributingPeriods >= 2, operations.count >= 2 else { return nil }
        return Array(operations.prefix(AssistantIntentParser.maxOperations))
    }

    private static func parseSavingsEffect(
        _ question: String,
        now: Date
    ) -> [AssistantOperationDTO]? {
        guard question.contains("省钱") && question.contains("效果") else { return nil }
        let unsupportedTime = [
            "今年", "本年", "去年", "最近", "上周", "本周", "下周",
            "上上个月", "上上月", "下个月", "下月", "下下个月", "下下月",
        ]
        guard !unsupportedTime.contains(where: question.contains) else { return nil }
        if question.contains("上上个月") || question.contains("上上月")
            || question.contains("昨天") || question.contains("前天")
            || question.contains("今天")
            || question.range(
                of: #"\d{4}-\d{2}|\d{1,2}月"#,
                options: .regularExpression
            ) != nil {
            return nil
        }
        let detected = detectedPeriods(in: question)
        let allowedPeriods = detected.filter {
            $0.period == "this_month" || $0.period == "last_month"
        }
        if allowedPeriods.count != detected.count {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let thisMonth = calendar.date(
            from: DateComponents(year: components.year, month: components.month, day: 1)
        ) else {
            return nil
        }

        let includesCurrentMonth = question.contains("本月") || question.contains("这个月")
        let laterStart = includesCurrentMonth
            ? thisMonth
            : calendar.date(byAdding: .month, value: -1, to: thisMonth) ?? thisMonth
        let earlierStart = calendar.date(byAdding: .month, value: -1, to: laterStart) ?? laterStart
        let laterEnd = includesCurrentMonth
            ? now
            : calendar.date(byAdding: .day, value: -1, to: thisMonth) ?? now
        let earlierEnd: Date
        if includesCurrentMonth {
            let elapsedDays = calendar.dateComponents(
                [.day],
                from: laterStart,
                to: calendar.startOfDay(for: laterEnd)
            ).day ?? 0
            let earlierMonthEnd = calendar.date(byAdding: .day, value: -1, to: thisMonth) ?? earlierStart
            let comparableEnd = calendar.date(
                byAdding: .day,
                value: elapsedDays,
                to: earlierStart
            ) ?? earlierStart
            earlierEnd = min(comparableEnd, earlierMonthEnd)
        } else {
            earlierEnd = calendar.date(byAdding: .day, value: -1, to: laterStart) ?? earlierStart
        }

        return [
            AssistantOperationDTO(
                type: "query_summary",
                start: formatDay(earlierStart, calendar: calendar),
                end: formatDay(earlierEnd, calendar: calendar),
                kind: "expense"
            ),
            AssistantOperationDTO(
                type: "query_summary",
                start: formatDay(laterStart, calendar: calendar),
                end: formatDay(laterEnd, calendar: calendar),
                kind: "expense"
            ),
        ]
    }

    private static func parseSavingsAdvice(
        _ question: String,
        categories: [Category],
        accounts: [Account],
        now: Date
    ) -> [AssistantOperationDTO]? {
        guard !question.contains("效果"),
              (question.contains("省钱") || question.contains("节省")),
              ["怎么", "如何", "建议", "方案", "帮我", "优化"].contains(where: question.contains)
        else {
            return nil
        }
        let requestedPeriods = detectedPeriods(in: question)
        if requestedPeriods.contains(where: { $0.period != "this_month" })
            || question.contains("上上个月") || question.contains("上上月")
            || question.contains("下下个月") || question.contains("下下月")
            || question.contains("下个月") || question.contains("下月")
            || question.range(
                of: #"\d{4}-\d{2}|\d{1,2}\s*月(?:\s*\d{1,2}\s*[日号])?"#,
                options: .regularExpression
            ) != nil
            || containsComparisonWord(question)
            || needsModelForFilteredQuery(question, categories: categories, accounts: accounts) {
            return nil
        }
        if let selection = dateSelection(in: question, now: now),
           selection.period != "this_month" {
            return nil
        }
        if containsUnsupportedPartialMonthCue(in: question) {
            return nil
        }
        return [
            AssistantOperationDTO(
                type: "query_summary",
                period: "this_month",
                kind: "expense"
            ),
            AssistantOperationDTO(
                type: "query_categories",
                period: "this_month",
                kind: "expense",
                limit: 5
            ),
            AssistantOperationDTO(
                type: "query_monthly_trend",
                period: "last_3_months",
                kind: "expense",
                limit: 3
            ),
        ]
    }

    private static func parseComparisonAnalysis(
        _ question: String,
        now: Date,
        categories: [Category],
        accounts: [Account]
    ) -> [AssistantOperationDTO]? {
        guard !needsModelForFilteredQuery(question, categories: categories, accounts: accounts),
              containsComparisonWord(question),
              ["为什么", "原因", "分析", "哪里", "建议", "优化", "怎么省", "能否省"]
                .contains(where: question.contains)
        else {
            return nil
        }
        let requested = requestedKinds(in: question)
        guard requested == ["expense"] || requested == ["income"] else { return nil }
        let kind = requested[0]
        let periods = Array(detectedPeriods(in: question).prefix(2))
        guard periods.count == 2 else { return nil }

        var operations: [AssistantOperationDTO] = []
        for item in periods {
            operations.append(AssistantOperationDTO(
                type: "query_summary",
                period: item.period,
                kind: kind
            ))
            operations.append(AssistantOperationDTO(
                type: "query_categories",
                period: item.period,
                kind: kind,
                limit: 5
            ))
        }
        let laterPeriod = periods.max { left, right in
            let leftStart = AgentDateResolver.range(
                period: left.period,
                start: nil,
                end: nil,
                now: now
            )?.start ?? ""
            let rightStart = AgentDateResolver.range(
                period: right.period,
                start: nil,
                end: nil,
                now: now
            )?.start ?? ""
            return leftStart < rightStart
        }
        if let laterPeriod {
            operations.append(AssistantOperationDTO(
                type: "query_top",
                period: laterPeriod.period,
                kind: kind,
                limit: 3
            ))
        }
        return operations
    }

    private static func dateSensitiveQueries(
        _ question: String,
        selection: DateSelection,
        now: Date
    ) -> [AssistantOperationDTO] {
        if isMonthlyTrendQuery(question, selection: selection) {
            let kinds = requestedKinds(in: question)
            let trendKinds = kinds == ["expense", "income"]
                ? ["expense", "income"]
                : [kinds == ["income"] ? "income" : "expense"]
            return trendKinds.map { kind in
                AssistantOperationDTO(
                    type: "query_monthly_trend",
                    period: selection.period,
                    start: selection.start,
                    end: selection.end,
                    kind: kind,
                    limit: 12
                )
            }
        }

        let asksForSingleTransaction = ["一笔", "哪笔", "交易", "记录"]
            .contains(where: question.contains)
        if isCategoryQuery(question), !(isTopQuery(question) && asksForSingleTransaction) {
            let kinds = requestedKinds(in: question)
            let categoryLimit = isTopQuery(question)
                ? limit(in: question, defaultLimit: 1, range: 1...10)
                : limit(in: question, defaultLimit: 10, range: 1...10)
            if kinds.isEmpty {
                return [
                    AssistantOperationDTO(
                        type: "query_categories",
                        period: selection.period,
                        start: selection.start,
                        end: selection.end,
                        kind: "expense",
                        limit: isTopQuery(question) ? categoryLimit : nil
                    ),
                ]
            }
            return kinds.map { kind in
                AssistantOperationDTO(
                    type: "query_categories",
                    period: selection.period,
                    start: selection.start,
                    end: selection.end,
                    kind: kind,
                    limit: isTopQuery(question) ? categoryLimit : nil
                )
            }
        }

        if isTopQuery(question) {
            return [
                AssistantOperationDTO(
                    type: "query_top",
                    period: selection.period,
                    start: selection.start,
                    end: selection.end,
                    kind: requestedKinds(in: question) == ["income"] ? "income" : "expense",
                    limit: limit(
                        in: question,
                        defaultLimit: asksForSingleTransaction ? 1 : 5,
                        range: 1...10
                    )
                ),
            ]
        }

        guard isSummaryQuery(question) else { return [] }
        let kind: String
        switch requestedKinds(in: question) {
        case ["expense"]: kind = "expense"
        case ["income"]: kind = "income"
        default: kind = "all"
        }
        return [
            AssistantOperationDTO(
                type: "query_summary",
                period: selection.period,
                start: selection.start,
                end: selection.end,
                kind: kind
            ),
        ]
    }

    // MARK: - 简单写入规则

    private static func parseSetBudget(_ question: String, now: Date) -> AssistantOperationDTO? {
        guard question.contains("预算"),
              ["设置", "设定", "设为", "设成", "调整", "修改"].contains(where: question.contains)
                || question.hasPrefix("设") else {
            return nil
        }

        let patterns = [
            #"预算\s*(?:为|到|成|设为|设成|调到|调到|调整到|[:：=])?\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)"#,
            #"[¥￥]\s*(\d+(?:\.\d{1,2})?)\s*(?:元|块)?\s*(?:的)?预算"#,
        ]
        guard let amount = patterns.lazy.compactMap({ firstMatch($0, in: question)?.groups[0] })
            .compactMap(Double.init)
            .first(where: { $0.isFinite && $0 >= 0 && $0 <= 100_000_000 }) else {
            return nil
        }

        let selection = dateSelection(in: question, now: now)
        let month = selection?.month
            ?? resolvedRange(selection, now: now).map { String($0.start.prefix(7)) }
            ?? AppDate.monthString(now)
        guard month.range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return AssistantOperationDTO(
            type: "set_budget",
            month: month,
            total: amount
        )
    }

    private static func parseDeleteByID(_ question: String) -> AssistantOperationDTO? {
        guard let groups = firstMatch(
            #"^\s*(?:请|帮我)?(?:删除|删掉)\s*(?:(?:交易|记录|账单)\s*)?(?:id\s*[:：=]?\s*)?([A-Za-z0-9_-]{6,})[\s。.!！]*$"#,
            in: question
        )?.groups, let id = groups[0], !id.isEmpty else {
            return nil
        }
        return AssistantOperationDTO(
            type: "delete_transaction",
            target: AssistantTargetDTO(id: id)
        )
    }

    private static func parseExplicitAdd(
        _ question: String,
        now: Date,
        accounts: [Account]
    ) -> AssistantOperationDTO? {
        guard let match = firstMatch(
            #"^\s*(?:(?:请帮我|麻烦帮我|帮我|请|麻烦|给我|帮忙)[，,\s]*)*(?:记一笔|记一下|记个账|记账|新增一笔|新增交易|新增账单)[：:，,\s]*(.+?)(?:[。.!！?？]|呢|吧|啊|呀)*\s*$"#,
            in: question
        ), let body = match.groups[0], !body.isEmpty else {
            return nil
        }
        return parseAddBody(body, isExplicit: true, now: now, accounts: accounts)
    }

    private static func parseNaturalAdd(
        _ question: String,
        now: Date,
        accounts: [Account]
    ) -> AssistantOperationDTO? {
        guard !containsStrongQuestionMarker(question),
              !["预算", "余额", "统计", "汇总", "分类", "账户", "最近", "搜索", "对比", "比较",
                "为什么", "原因", "分析", "建议", "预测", "最高", "最低", "排名", "排行"]
                .contains(where: question.contains) else {
            return nil
        }
        return parseAddBody(question, isExplicit: false, now: now, accounts: accounts)
    }

    private static func parseAddBody(
        _ rawBody: String,
        isExplicit: Bool,
        now: Date,
        accounts: [Account]
    ) -> AssistantOperationDTO? {
        var body = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty,
              !body.contains("转账"),
              !AssistantChineseNumberParser.hasFractionalYuanAmount(in: body) else {
            return nil
        }

        var category: String?
        if let match = firstMatch(
            #"(?:分类|类别)\s*(?:[:：=]|为|是)\s*([^\s，,。]{1,16})(?=\s|[,，。]|$)"#,
            in: body
        ), let value = match.groups[0] {
            category = value.trimmingCharacters(in: .whitespaces)
            body = replace(match.fullRange, in: body, with: " ")
        }

        let date: String?
        switch extractAndStripDate(from: &body, now: now) {
        case .none:
            date = nil
        case .date(let value):
            date = value
        case .invalid:
            return nil
        }
        let account = extractDeclaredAccount(
            from: &body,
            accounts: accounts
        )
        body = body
            .replacingOccurrences(of: #"[,，。.!！]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }

        let incomeWords = ["收入", "进账", "赚了", "到账", "收款", "工资", "奖金", "收到"]
        let expenseWords = ["花了", "花费", "消费", "用了", "付了", "支付", "支出", "买"]
        let mentionsIncome = incomeWords.contains(where: body.contains)
        let mentionsExpense = expenseWords.contains(where: body.contains)
        let kind = mentionsIncome && !mentionsExpense ? "income" : "expense"

        let verbPattern = #"(?:购买了?|买了?|花了|花费了?|消费了?|用了|付了|支付了?|支出|收入|进账|收到|赚了)"#
        let patterns: [(pattern: String, amountGroup: Int, merchantGroup: Int?)] = [
            (
                "^" + verbPattern + #"\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*(?:元|块|块钱)?\s*(?:(?:给|在)?\s*(.{1,24}))?$"#,
                0, 1
            ),
            (
                #"^[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*(?:元|块|块钱)?$"#,
                0, nil
            ),
            (
                #"^[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*(?:元|块|块钱)\s*(.{1,24})$"#,
                0, 1
            ),
            (
                #"^[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s+(.{1,24})$"#,
                0, 1
            ),
            (
                "^(.*?)" + verbPattern + #"\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*(?:元|块|块钱)?$"#,
                1, 0
            ),
            (
                #"^(.{1,24}?)\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*(?:元|块|块钱)?$"#,
                1, 0
            ),
        ]

        let hasCurrency = body.range(of: #"(?:[¥￥]\s*\d|\d\s*(?:元|块))"#,
                                     options: .regularExpression) != nil
        let hasSpendVerb = mentionsIncome || mentionsExpense

        for item in patterns {
            guard let match = firstMatch(item.pattern, in: body),
                  item.amountGroup >= 0, item.amountGroup < match.groups.count,
                  let amountText = match.groups[item.amountGroup],
                  let amount = Double(amountText),
                  amount.isFinite, amount > 0, amount <= 100_000_000 else {
                continue
            }
            if !isExplicit, date == nil, !hasCurrency, !hasSpendVerb { continue }

            var merchant: String?
            if let group = item.merchantGroup, group >= 0, group < match.groups.count,
               let raw = match.groups[group] {
                merchant = cleanMerchant(raw)
            }
            if !isExplicit, merchant == nil, !hasSpendVerb { continue }
            return AssistantOperationDTO(
                type: "add_transaction",
                kind: kind,
                amount: amount,
                category: category,
                account: account,
                merchant: merchant,
                date: date
            )
        }

        let chinesePatterns: [(pattern: String, amountGroup: Int, merchantGroup: Int?)] = [
            (
                "^" + verbPattern + #"\s*[¥￥]?\s*([零〇一二两三四五六七八九十百千万]+)\s*(?:块钱|元|块)\s*(?:(?:给|在)?\s*(.{1,24}))?$"#,
                0, 1
            ),
            (
                #"^[¥￥]?\s*([零〇一二两三四五六七八九十百千万]+)\s*(?:块钱|元|块)$"#,
                0, nil
            ),
            (
                #"^[¥￥]?\s*([零〇一二两三四五六七八九十百千万]+)\s*(?:块钱|元|块)\s*(.{1,24})$"#,
                0, 1
            ),
            (
                "^(.*?)" + verbPattern + #"\s*[¥￥]?\s*([零〇一二两三四五六七八九十百千万]+)\s*(?:块钱|元|块)$"#,
                1, 0
            ),
            (
                #"^(.{0,28}?)\s*[¥￥]?\s*([零〇一二两三四五六七八九十百千万]+)\s*(?:块钱|元|块)$"#,
                1, 0
            ),
        ]
        for item in chinesePatterns {
            guard let match = firstMatch(item.pattern, in: body),
                  item.amountGroup < match.groups.count,
                  let rawAmount = match.groups[item.amountGroup],
                  let amount = AssistantChineseNumberParser.integer(rawAmount),
                  amount.isFinite, amount > 0, amount <= 100_000_000 else {
                continue
            }
            var merchant: String?
            if let group = item.merchantGroup, group < match.groups.count,
               let raw = match.groups[group] {
                merchant = cleanMerchant(raw)
            }
            if isExplicit || merchant != nil || hasSpendVerb {
                return AssistantOperationDTO(
                    type: "add_transaction",
                    kind: kind,
                    amount: amount,
                    category: category,
                    account: account,
                    merchant: merchant,
                    date: date
                )
            }
        }
        return nil
    }

    private struct AccountReferenceMatch {
        let range: NSRange
        let accountName: String
    }

    static func deterministicAccountHint(
        in rawQuestion: String,
        accounts: [Account],
        now: Date
    ) -> String? {
        var body = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        body = body.replacingOccurrences(
            of: #"^\s*(?:那\s*)?(?:(?:请帮我|麻烦帮我|帮我|请|麻烦|给我|帮忙)[，,\s]*)*(?:记一笔|记一下|记个账|记账|新增一笔|新增交易|新增账单)[：:，,\s]*"#,
            with: " ",
            options: .regularExpression
        )
        body = removingValidDateEvidence(from: body, now: now)
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return extractDeclaredAccount(
            from: &body,
            accounts: accounts
        )
    }

    private static func extractDeclaredAccount(
        from body: inout String,
        accounts: [Account]
    ) -> String? {
        let unconditionalPatterns = [
            #"(?:使用|用|通过|从|由|走|刷)\s*([^\s，,。]{1,16}?)\s*(?:支付|付款|付了|付|扣款)"#,
            #"(?:^|[\s，,])([^\s，,。]{1,12}?(?:卡|银行|钱包|账户))\s*(?:支付|付款|付了|付|扣款)"#,
            #"(支付宝花呗|支付宝余额宝|微信零钱通|微信分付|微信月付|京东白条|云闪付|花呗|余额宝|零钱通|备用金|借呗|微信|支付宝|银行卡|储蓄卡|信用卡|现金|白条)\s*(?:支付|付款|扣款)"#,
        ]
        for pattern in unconditionalPatterns {
            guard let match = firstMatch(pattern, in: body),
                  let value = match.groups[0] else {
                continue
            }
            let account = resolvedAccountName(
                value.trimmingCharacters(in: .whitespaces),
                accounts: accounts
            )
            body = replace(match.fullRange, in: body, with: " ")
            return account
        }

        if let match = firstMatch(
            #"(?:在|拿|以|经由)\s*([^\s，,。]{1,16}?)\s*(?:支付|付款|付了|付|扣款)"#,
            in: body
        ), let value = match.groups[0] {
            let raw = value.trimmingCharacters(in: .whitespaces)
            let account = resolvedAccountName(raw, accounts: accounts)
            if account != raw || looksLikeAccountReference(raw) {
                body = replace(match.fullRange, in: body, with: " ")
                return account
            }
        }

        if let account = extractAccountReference(
            from: &body,
            accounts: accounts
        ).account {
            return account
        }

        guard let match = firstMatch(
            #"(?:账户|付款方式)\s*(?:[:：=]|为|是)?\s*([^\s，,。]{1,16})(?=\s|[,，。]|$)"#,
            in: body
        ), let value = match.groups[0] else {
            return nil
        }
        let account = resolvedAccountName(
            value.trimmingCharacters(in: .whitespaces),
            accounts: accounts
        )
        body = replace(match.fullRange, in: body, with: " ")
        return account
    }

    private static func removingValidDateEvidence(
        from body: String,
        now: Date
    ) -> String {
        guard case .valid(_, _, let location, let length) =
                AssistantDatePhraseParser.resolution(in: body, now: now) else {
            return body
        }
        return replace(
            NSRange(location: location, length: length),
            in: body,
            with: " "
        )
    }

    private static func looksLikeAccountReference(_ raw: String) -> Bool {
        let value = foldedAccountText(raw)
        let markers = [
            "卡", "银行", "账户", "钱包", "微信", "支付宝", "现金",
            "花呗", "余额宝", "零钱通", "借呗", "分付", "月付",
            "京东白条", "云闪付", "备用金",
        ]
        if markers.contains(where: value.contains) { return true }
        let bankAbbreviations = [
            "招行", "工行", "建行", "农行", "中行", "交行", "邮储", "浦发",
            "民生", "兴业", "光大", "中信", "华夏", "广发", "平安", "浙商",
            "渤海", "恒丰",
        ]
        return bankAbbreviations.contains(where: value.contains)
            || value.hasSuffix("行")
    }

    static func deterministicCategoryHint(
        in rawQuestion: String,
        categories: [Category],
        kind: String
    ) -> String? {
        let type: TxType = kind == "income" ? .income : .expense
        if let match = firstMatch(
            #"(?:分类|类别)\s*(?:[:：=]|为|是)\s*([^\s，,。]{1,16})(?=\s|[,，。]|$)"#,
            in: rawQuestion
        ), let value = match.groups[0] {
            switch LedgerEntityResolver.matchCategory(
                value,
                type: type,
                categories: categories
            ) {
            case .resolved(let category):
                return category.name
            case .ambiguous, .notFound:
                return nil
            }
        }

        let title = rawQuestion.folding(
            options: [.caseInsensitive, .widthInsensitive],
            locale: Locale(identifier: "zh_CN")
        )
        let nameMatches = categories.filter {
            $0.type == type && $0.name.count >= 2 && title.contains($0.name)
        }
        if !nameMatches.isEmpty {
            let uniqueNames = Set(nameMatches.map(\.name))
            return uniqueNames.count == 1 ? nameMatches.max {
                $0.name.count < $1.name.count
            }?.name : nil
        }

        let aliases: [(name: String, words: [String])] = [
            ("餐饮", ["吃饭", "早饭", "早餐", "午饭", "午餐", "晚饭", "晚餐", "外卖", "咖啡", "奶茶", "美团", "饿了么"]),
            ("交通", ["打车", "地铁", "公交", "加油", "停车", "通勤"]),
            ("购物", ["网购", "超市", "商场", "淘宝", "京东", "拼多多"]),
            ("居住", ["房租", "水电", "物业", "燃气"]),
            ("娱乐", ["电影", "游戏", "旅游", "会员"]),
            ("医疗", ["看病", "买药", "医院"]),
            ("教育", ["学费", "课程", "书籍"]),
            ("工资", ["工资", "薪资", "发薪"]),
            ("奖金", ["奖金", "年终奖", "绩效"]),
            ("理财", ["理财", "利息", "分红", "收益"]),
        ]
        for item in aliases where item.words.contains(where: title.contains) {
            let matches = categories.filter {
                $0.type == type && $0.name == item.name
            }
            return matches.count == 1 ? matches[0].name : nil
        }
        return nil
    }

    private static func extractAccountReference(
        from body: inout String,
        accounts: [Account]
    ) -> (account: String?, changed: Bool) {
        let effectiveAccounts = accounts.isEmpty ? Account.defaults : accounts
        let aliasGroups: [(name: String, aliases: [String])] = [
            ("微信", ["微信支付", "微信钱包", "WeChat", "微信"]),
            ("支付宝", ["支付宝", "Alipay"]),
            ("银行卡", ["银行卡", "储蓄卡", "信用卡"]),
            ("现金", ["现金"]),
        ]

        var descriptors: [(token: String, accountName: String)] = []
        var seenTokens = Set<String>()
        for account in effectiveAccounts {
            let name = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = foldedAccountText(name)
            if seenTokens.insert(key).inserted {
                descriptors.append((name, name))
            }
        }
        for group in aliasGroups {
            for alias in group.aliases {
                let key = foldedAccountText(alias)
                guard seenTokens.insert(key).inserted else { continue }
                let resolved = resolvedAccountName(
                    alias,
                    accounts: effectiveAccounts
                )
                if effectiveAccounts.contains(where: {
                    foldedAccountText($0.name) == foldedAccountText(resolved)
                }) {
                    descriptors.append((alias, resolved))
                }
            }
        }
        descriptors.sort { $0.token.count > $1.token.count }

        let source = body as NSString
        var matches: [AccountReferenceMatch] = []
        for descriptor in descriptors {
            var searchLocation = 0
            while searchLocation < source.length {
                let searchRange = NSRange(
                    location: searchLocation,
                    length: source.length - searchLocation
                )
                let found = source.range(
                    of: descriptor.token,
                    options: [.caseInsensitive],
                    range: searchRange
                )
                guard found.location != NSNotFound else { break }
                let expanded = expandedPaymentRange(
                    around: found,
                    in: source
                )
                if isPlausibleAccountMatch(
                    tokenRange: found,
                    expandedRange: expanded,
                    in: source
                ) && !matches.contains(where: {
                    NSIntersectionRange($0.range, expanded).length > 0
                }) {
                    matches.append(AccountReferenceMatch(
                        range: expanded,
                        accountName: descriptor.accountName
                    ))
                }
                searchLocation = NSMaxRange(found)
            }
        }
        guard !matches.isEmpty else { return (nil, false) }

        let accountNames = Set(matches.map(\.accountName))
        guard accountNames.count == 1, let accountName = accountNames.first else {
            return (nil, false)
        }
        var updated = body
        for match in matches.sorted(by: { $0.range.location > $1.range.location }) {
            guard match.range.location >= 0,
                  NSMaxRange(match.range) <= (updated as NSString).length else {
                continue
            }
            updated = replace(match.range, in: updated, with: " ")
        }
        body = updated
        return (accountName, true)
    }

    private static func resolvedAccountName(
        _ raw: String,
        accounts: [Account]
    ) -> String {
        let effectiveAccounts = accounts.isEmpty ? Account.defaults : accounts
        let key = foldedAccountText(raw)
        guard !key.isEmpty else { return raw }

        if let exact = effectiveAccounts.first(where: {
            foldedAccountText($0.name) == key
        }) {
            return exact.name
        }

        let aliasGroups: [(name: String, aliases: [String])] = [
            ("微信", ["微信支付", "微信钱包", "wechat", "微信"]),
            ("支付宝", ["支付宝", "alipay"]),
            ("银行卡", ["银行卡", "储蓄卡", "信用卡"]),
            ("现金", ["现金"]),
        ]
        if let group = aliasGroups.first(where: { group in
            foldedAccountText(group.name) == key
                || group.aliases.contains(where: { foldedAccountText($0) == key })
        }) {
            if let exactTarget = effectiveAccounts.first(where: {
                foldedAccountText($0.name) == foldedAccountText(group.name)
            }) {
                return exactTarget.name
            }
            if key == foldedAccountText("信用卡"),
               let bankCard = effectiveAccounts.first(where: {
                   foldedAccountText($0.name) == foldedAccountText("银行卡")
               }) {
                return bankCard.name
            }
        }

        guard key.count >= 2,
              case .resolved(let account) = LedgerEntityResolver.matchAccount(
                  key,
                  accounts: effectiveAccounts
              ) else {
            return raw
        }
        return account.name
    }

    private static func isPlausibleAccountMatch(
        tokenRange: NSRange,
        expandedRange: NSRange,
        in source: NSString
    ) -> Bool {
        let tokenEnd = NSMaxRange(tokenRange)
        let expandedEnd = NSMaxRange(expandedRange)
        let suffix = source.substring(from: tokenEnd)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let qualifierPrefixes = [
            "花呗", "余额宝", "零钱通", "备用金", "借呗",
        ]
        if qualifierPrefixes.contains(where: suffix.hasPrefix) {
            return false
        }

        let expandedBeforeToken = expandedRange.location < tokenRange.location
        let expandedAfterToken = expandedEnd > tokenEnd
        if expandedBeforeToken || expandedAfterToken {
            return true
        }
        let prefix = source.substring(to: tokenRange.location)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet.punctuationCharacters)
        let trimmedSuffix = suffix.trimmingCharacters(in: CharacterSet.punctuationCharacters)
        if prefix.isEmpty || trimmedSuffix.isEmpty { return true }
        return suffix.range(
            of: #"\s*[¥￥]?(?:\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)"#,
            options: [.regularExpression, .anchored]
        ) != nil
    }

    private static func expandedPaymentRange(
        around tokenRange: NSRange,
        in source: NSString
    ) -> NSRange {
        var location = tokenRange.location
        var length = tokenRange.length

        if location > 0 {
            let prefix = source.substring(to: location) as NSString
            if let regex = try? NSRegularExpression(
                pattern: #"(?:(?:账户|付款方式)\s*(?:[:：=]|为|是)?\s*|(?:使用|通过|用|刷)\s*)$"#
            ), let match = regex.firstMatch(
                in: prefix as String,
                range: NSRange(location: 0, length: prefix.length)
            ) {
                location = match.range.location
                length += tokenRange.location - location
            }
        }

        let end = NSMaxRange(tokenRange)
        if end < source.length {
            let suffix = source.substring(from: end) as NSString
            if let regex = try? NSRegularExpression(
                pattern: #"^\s*(?:支付|付款|付了|付)"#
            ), let match = regex.firstMatch(
                in: suffix as String,
                range: NSRange(location: 0, length: suffix.length)
            ) {
                length += match.range.length
            }
        }
        return NSRange(location: location, length: length)
    }

    private static func foldedAccountText(_ raw: String) -> String {
        raw
            .precomposedStringWithCompatibilityMapping
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "zh_CN")
            )
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
    }

    // MARK: - 日期

    private static func dateSelection(in question: String, now: Date) -> DateSelection? {
        if question.range(
            of: #"(?:(?:今年|去年|明年|大前年|前年|大后年|后年)\s*|(?:\d{4}|[二〇零○一三四五六七八九]{4})\s*年\s*)(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[号日]"#,
            options: .regularExpression
        ) != nil {
            return nil
        }
        if let partial = partialMonthDaySelection(in: question, now: now) {
            return partial
        }
        if let partial = partialMonthSegmentSelection(in: question, now: now) {
            return partial
        }
        if containsUnsupportedPartialMonthCue(in: question) {
            return nil
        }
        if let twoMonthsAgo = wholeMonthSelection(
            offset: -2,
            tokens: ["上上个月", "上上月"],
            in: question,
            now: now
        ) {
            return twoMonthsAgo
        }
        if let twoMonthsLater = wholeMonthSelection(
            offset: 2,
            tokens: ["下下个月", "下下月"],
            in: question,
            now: now
        ) {
            return twoMonthsLater
        }

        let dateExpressions = AssistantDatePhraseParser.expressions(in: question, now: now)
        if !dateExpressions.isEmpty {
            guard dateExpressions.allSatisfy({ $0.day != nil }) else { return nil }
            let days = dateExpressions.compactMap(\.day).sorted()
            guard let first = days.first, let last = days.last else { return nil }
            return DateSelection(
                start: first,
                end: last,
                month: String(first.prefix(7))
            )
        }

        if let match = firstMatch(#"(?<!\d)(\d{4}-\d{2})(?!\d)"#, in: question),
           let month = match.groups[0], let parsed = AppDate.parseMonth(month) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let days = calendar.range(of: .day, in: .month, for: parsed)?.count ?? 0
            guard days > 0 else { return nil }
            return DateSelection(
                start: "\(month)-01",
                end: "\(month)-\(String(format: "%02d", days))",
                month: month
            )
        }

        if let expression = monthExpression(in: question) {
            guard let selection = wholeMonthSelection(
                from: expression,
                now: now
            ) else {
                return nil
            }
            return selection
        }

        guard let period = singlePeriod(in: question) else { return nil }
        return DateSelection(period: period)
    }

    private enum MonthExpression {
        case absolute(year: Int?, relativeYear: String?, month: String)
    }

    private static func monthExpression(in question: String) -> MonthExpression? {
        let yearPattern = #"(?:(今年|去年|明年|大前年|前年|大后年|后年)\s*|(\d{4})\s*年\s*|([二〇零○一三四五六七八九]{4})\s*年\s*)?"#
        let monthPattern = #"(\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月"#
        if let match = firstMatch(
            yearPattern + monthPattern,
            in: question
        ), let month = match.groups[3] {
            return .absolute(
                year: match.groups[1].flatMap(Int.init)
                    ?? match.groups[2].flatMap(chineseYearValue),
                relativeYear: match.groups[0],
                month: month
            )
        }
        return nil
    }

    private static func wholeMonthSelection(
        from expression: MonthExpression,
        now: Date
    ) -> DateSelection? {
        switch expression {
        case .absolute(let year, let relativeYear, let rawMonth):
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let currentParts = calendar.dateComponents([.year], from: now)
            let resolvedYear: Int?
            if let year {
                resolvedYear = year
            } else if let relativeYear {
                guard let currentYear = currentParts.year else { return nil }
                switch relativeYear {
                case "今年": resolvedYear = currentYear
                case "去年": resolvedYear = currentYear - 1
                case "明年": resolvedYear = currentYear + 1
                case "大前年": resolvedYear = currentYear - 3
                case "前年": resolvedYear = currentYear - 2
                case "大后年": resolvedYear = currentYear + 3
                case "后年": resolvedYear = currentYear + 2
                default: resolvedYear = nil
                }
            } else {
                resolvedYear = currentParts.year
            }
            guard let resolvedYear else { return nil }
            let month: Int?
            if let numeric = Int(rawMonth) {
                month = numeric
            } else if let value = AssistantChineseNumberParser.integer(rawMonth),
                      value.isFinite, value.rounded() == value {
                month = Int(value)
            } else {
                month = nil
            }
            guard let month, (1...12).contains(month),
                  let monthStart = calendar.date(from: DateComponents(
                      year: resolvedYear,
                      month: month,
                      day: 1
                  )),
                  let days = calendar.range(of: .day, in: .month, for: monthStart)?.count,
                  days > 0 else {
                return nil
            }
            let monthKey = String(format: "%04d-%02d", resolvedYear, month)
            return DateSelection(
                start: "\(monthKey)-01",
                end: "\(monthKey)-\(String(format: "%02d", days))",
                month: monthKey
            )
        }
    }

    private static func partialMonthDaySelection(
        in question: String,
        now: Date
    ) -> DateSelection? {
        guard let match = firstMatch(
            #"(上上个月|上上月|上个月|上月|这个月|本月|下下个月|下下月|下个月|下月)\s*((?:\d{1,2})|(?:[一二两三四五六七八九十]{1,3}))\s*[号日](?:\s*(?:到|至|~|-)\s*((?:\d{1,2})|(?:[一二两三四五六七八九十]{1,3}))\s*[号日]?)?"#,
            in: question
        ), let monthWord = match.groups[0],
            let startText = match.groups[1], let startDay = flexibleDay(startText) else {
            return nil
        }

        let offset: Int
        switch monthWord {
        case "上上个月", "上上月": offset = -2
        case "上个月", "上月": offset = -1
        case "下下个月", "下下月": offset = 2
        case "下个月", "下月": offset = 1
        default: offset = 0
        }
        let endDay = match.groups[2].flatMap(flexibleDay) ?? startDay
        guard endDay >= startDay else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let monthStart = calendar.date(from: DateComponents(year: components.year, month: components.month, day: 1)),
              let targetMonth = calendar.date(byAdding: .month, value: offset, to: monthStart) else {
            return nil
        }
        let targetParts = calendar.dateComponents([.year, .month], from: targetMonth)
        guard let year = targetParts.year, let month = targetParts.month,
              let startDate = calendar.date(from: DateComponents(year: year, month: month, day: startDay)),
              let endDate = calendar.date(from: DateComponents(year: year, month: month, day: endDay)) else {
            return nil
        }

        let startParts = calendar.dateComponents([.year, .month, .day], from: startDate)
        let endParts = calendar.dateComponents([.year, .month, .day], from: endDate)
        guard startParts.year == year, startParts.month == month, startParts.day == startDay,
              endParts.year == year, endParts.month == month, endParts.day == endDay else {
            return nil
        }

        let start = formatDay(startDate, calendar: calendar)
        let end = formatDay(endDate, calendar: calendar)
        return DateSelection(start: start, end: end, month: String(start.prefix(7)))
    }

    private static func partialMonthSegmentSelection(
        in question: String,
        now: Date
    ) -> DateSelection? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let targetMonth: Date
        let segment: String
        if let match = firstMatch(
            #"(上上个月|上上月|上个月|上月|这个月|本月|下下个月|下下月|下个月|下月)\s*(上旬|中旬|下旬|整月)"#,
            in: question
        ), let monthWord = match.groups[0], let matchedSegment = match.groups[1] {
            let offset: Int
            switch monthWord {
            case "上上个月", "上上月": offset = -2
            case "上个月", "上月": offset = -1
            case "下下个月", "下下月": offset = 2
            case "下个月", "下月": offset = 1
            default: offset = 0
            }
            let components = calendar.dateComponents([.year, .month], from: now)
            guard let currentMonth = calendar.date(from: DateComponents(
                year: components.year,
                month: components.month,
                day: 1
            )),
            let resolvedMonth = calendar.date(
                byAdding: .month,
                value: offset,
                to: currentMonth
            ) else {
                return nil
            }
            targetMonth = resolvedMonth
            segment = matchedSegment
        } else if let match = firstMatch(
            #"(?:(今年|去年|明年|大前年|前年|大后年|后年)\s*|(\d{4})\s*年\s*|([二〇零○一三四五六七八九]{4})\s*年\s*)?(\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月\s*(上旬|中旬|下旬|整月)"#,
            in: question
        ), let rawMonth = match.groups[3], let matchedSegment = match.groups[4] {
            let currentYear = calendar.component(.year, from: now)
            let year: Int?
            if let rawYear = match.groups[1], let numericYear = Int(rawYear) {
                year = numericYear
            } else if let rawChineseYear = match.groups[2],
                      let numericYear = chineseYearValue(rawChineseYear) {
                year = numericYear
            } else if let relativeYear = match.groups[0] {
                switch relativeYear {
                case "今年": year = currentYear
                case "去年": year = currentYear - 1
                case "明年": year = currentYear + 1
                case "大前年": year = currentYear - 3
                case "前年": year = currentYear - 2
                case "大后年": year = currentYear + 3
                case "后年": year = currentYear + 2
                default: year = nil
                }
            } else {
                year = currentYear
            }
            let month: Int?
            if let numericMonth = Int(rawMonth) {
                month = numericMonth
            } else if let numericMonth = AssistantChineseNumberParser.integer(rawMonth),
                      numericMonth.isFinite, numericMonth.rounded() == numericMonth {
                month = Int(numericMonth)
            } else {
                month = nil
            }
            guard let year, let month, (1...12).contains(month),
                  let resolvedMonth = calendar.date(from: DateComponents(
                      year: year,
                      month: month,
                      day: 1
                  )) else {
                return nil
            }
            targetMonth = resolvedMonth
            segment = matchedSegment
        } else {
            return nil
        }

        guard
        let days = calendar.range(of: .day, in: .month, for: targetMonth)?.count,
        days > 0 else {
            return nil
        }
        let startDay: Int
        let endDay: Int
        switch segment {
        case "上旬":
            startDay = 1
            endDay = min(10, days)
        case "中旬":
            startDay = 11
            endDay = min(20, days)
        case "下旬":
            startDay = 21
            endDay = days
        case "整月":
            startDay = 1
            endDay = days
        default:
            return nil
        }
        guard startDay <= endDay,
              let startDate = calendar.date(byAdding: .day, value: startDay - 1, to: targetMonth),
              let endDate = calendar.date(byAdding: .day, value: endDay - 1, to: targetMonth) else {
            return nil
        }
        let start = formatDay(startDate, calendar: calendar)
        let end = formatDay(endDate, calendar: calendar)
        return DateSelection(start: start, end: end, month: String(start.prefix(7)))
    }

    private static func containsUnsupportedPartialMonthCue(in question: String) -> Bool {
        ["月初", "月底", "月末", "上半月", "下半月", "周末"]
            .contains(where: question.contains)
    }

    private static func chineseYearValue(_ raw: String) -> Int? {
        let digits = raw.filter { !$0.isWhitespace && $0 != "年" }
        guard digits.count == 4 else { return nil }
        let map: [Character: String] = [
            "二": "2", "〇": "0", "零": "0", "○": "0", "一": "1",
            "三": "3", "四": "4", "五": "5", "六": "6", "七": "7",
            "八": "8", "九": "9",
        ]
        var text = ""
        for character in digits {
            guard let value = map[character] else { return nil }
            text.append(value)
        }
        return Int(text)
    }

    private static func wholeMonthSelection(
        offset: Int,
        tokens: [String],
        in question: String,
        now: Date
    ) -> DateSelection? {
        guard tokens.contains(where: question.contains) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let currentMonth = calendar.date(
            from: DateComponents(year: components.year, month: components.month, day: 1)
        ), let targetMonth = calendar.date(byAdding: .month, value: offset, to: currentMonth),
            let days = calendar.range(of: .day, in: .month, for: targetMonth)?.count else {
            return nil
        }
        let start = formatDay(targetMonth, calendar: calendar)
        let end = String(format: "%04d-%02d-%02d",
                         calendar.component(.year, from: targetMonth),
                         calendar.component(.month, from: targetMonth),
                         days)
        return DateSelection(start: start, end: end, month: String(start.prefix(7)))
    }

    private static func extractAndStripDate(
        from body: inout String,
        now: Date
    ) -> DateExtraction {
        switch AssistantDatePhraseParser.resolution(in: body, now: now) {
        case .none:
            return .none
        case .invalid, .multiple:
            return .invalid
        case .valid(let day, _, let location, let length):
            body = replace(
                NSRange(location: location, length: length),
                in: body,
                with: " "
            )
            return .date(day)
        }
    }

    private static func singlePeriod(in question: String) -> String? {
        let detected = detectedPeriods(in: question)
        return detected.count == 1 ? detected[0].period : nil
    }

    private static func detectedPeriods(in question: String) -> [(period: String, location: Int)] {
        let groups: [(period: String, tokens: [String])] = [
            ("last_7_days", ["最近7天", "最近七天", "近7天", "近七天"]),
            ("last_30_days", ["最近30天", "最近三十天", "近30天", "近三十天"]),
            ("last_90_days", ["最近90天", "最近九十天", "近90天", "近九十天"]),
            ("last_3_months", ["最近3个月", "最近三个月", "近3个月", "近三个月"]),
            ("last_6_months", ["最近6个月", "最近六个月", "近6个月", "近六个月"]),
            ("last_12_months", ["最近12个月", "最近十二个月", "近12个月", "近十二个月"]),
            ("today", ["今天", "今日"]),
            ("yesterday", ["昨天", "昨日"]),
            ("this_week", ["本周", "这周", "本星期", "这个星期"]),
            ("last_week", ["上周", "上星期", "上个星期"]),
            ("this_month", ["本月", "这个月"]),
            ("last_month", ["上个月", "上月"]),
            ("next_month", ["下个月", "下月"]),
            ("this_year", ["今年", "本年"]),
            ("last_year", ["去年"]),
        ]

        var result: [(String, Int)] = []
        for group in groups {
            var searchable = question
            if group.period == "last_month" {
                searchable = searchable
                    .replacingOccurrences(of: "上上个月", with: "    ")
                    .replacingOccurrences(of: "上上月", with: "   ")
            } else if group.period == "next_month" {
                searchable = searchable
                    .replacingOccurrences(of: "下下个月", with: "    ")
                    .replacingOccurrences(of: "下下月", with: "   ")
            }
            var best: Int?
            for token in group.tokens {
                guard let range = searchable.range(of: token) else { continue }
                let location = searchable.distance(
                    from: searchable.startIndex,
                    to: range.lowerBound
                )
                best = min(best ?? location, location)
            }
            if let best {
                result.append((group.period, best))
            }
        }
        return result.sorted { $0.1 < $1.1 }.map { (period: $0.0, location: $0.1) }
    }

    private static func resolvedRange(_ selection: DateSelection?, now: Date) -> AgentDateRange? {
        guard let selection else { return nil }
        if let start = selection.start, let end = selection.end {
            return AgentDateRange(start: start, end: end)
        }
        return AgentDateResolver.range(period: selection.period, start: nil, end: nil, now: now)
    }

    /// 供最小指代追问复用完整的公开日期表达，避免悄悄忽略显式日期和月份。
    static func resolvedDateRange(in question: String, now: Date = Date()) -> AgentDateRange? {
        let cleaned = question
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 400 else { return nil }
        return resolvedRange(dateSelection(in: cleaned, now: now), now: now)
    }

    // MARK: - 语义判定

    private static func requestedKinds(in question: String) -> [String] {
        if question.contains("收支") { return ["expense", "income"] }
        let incomeWords = ["收入", "进账", "赚了", "赚多少", "到账", "收款", "工资", "奖金", "理财"]
        let expenseWords = ["支出", "开销", "花费", "花销", "消费", "花了", "花多少",
                            "用了", "付了", "开支", "花得", "花多", "花少",
                            "多花", "少花", "多花了", "少花了"]
        let income = incomeWords.contains(where: question.contains)
        let expense = expenseWords.contains(where: question.contains)
        if income && expense { return ["expense", "income"] }
        if income { return ["income"] }
        if expense { return ["expense"] }
        return []
    }

    private static func isSummaryQuery(_ question: String) -> Bool {
        let strongMarkers = [
            "多少", "几笔", "统计", "汇总", "合计", "一共", "总共", "结余",
            "情况", "怎么样", "怎样", "分析", "吗", "？", "?",
        ]
        let financeWords = [
            "开销", "支出", "收入", "收支", "消费", "花费", "花销", "花了", "花多少",
            "用了", "开支", "进账", "赚了", "赚多少", "花得", "花多", "花少",
            "多花", "少花", "多花了", "少花了",
        ]
        let hasStrong = strongMarkers.contains(where: question.contains)
        let hasFinance = financeWords.contains(where: question.contains)
        let hasViewVerb = ["查", "看看", "看一下", "算一下"].contains(where: question.contains)

        if hasStrong && (hasFinance || hasViewVerb) { return true }
        if hasViewVerb && hasFinance { return true }
        if hasFinance && !containsMonetaryAmount(question) { return true }
        return false
    }

    private static func isTopQuery(_ question: String) -> Bool {
        ["TOP", "top", "Top", "大额", "最大", "最贵", "最高", "花得最多", "花最多", "支出排行", "消费排行"]
            .contains(where: question.contains)
    }

    private static func isMonthlyTrendQuery(
        _ question: String,
        selection: DateSelection
    ) -> Bool {
        let monthly = ["每月", "逐月", "月度趋势", "每月趋势", "每个月"]
            .contains(where: question.contains)
        let trend = ["走势", "趋势", "变化", "怎么变", "变动", "波动"]
            .contains(where: question.contains)
        let finance = ["支出", "开销", "花费", "消费", "收入", "进账", "赚钱", "花销", "收支"]
            .contains(where: question.contains)
        guard finance else { return false }
        if monthly && (trend || finance) { return true }
        return trend && (selection.period != nil || selection.start != nil || selection.end != nil)
    }

    private static func isCategoryQuery(_ question: String) -> Bool {
        if isListCategoriesQuery(question) { return false }
        let direct = ["分类", "类别", "构成", "占比", "各分类"]
            .contains(where: question.contains)
        let whereSpent = ["花哪", "花在哪里", "钱都花", "消费都去哪", "支出都去哪"]
            .contains(where: question.contains)
        let purpose = [
            "用来干嘛", "主要用来", "主要花", "花在什么", "花在啥", "钱花在",
            "主要消费", "主要支出", "消费构成", "支出构成", "开销构成", "主要用途",
        ].contains(where: question.contains)
        return direct || whereSpent || purpose
    }

    private static func isBudgetQuery(_ question: String) -> Bool {
        guard question.contains("预算") else { return false }
        return ["多少", "查", "查看", "看看", "剩", "用了", "情况", "超支", "执行", "还有",
                "本月", "这个月", "上月", "上个月"]
            .contains(where: question.contains)
    }

    private static func isRecentQuery(_ question: String) -> Bool {
        guard question.contains("最近") else { return false }
        if question.range(
            of: #"最近\s*(?:[0-9一二三四五六七八九十两几]+\s*(?:个)?(?:月|周|年|天))"#,
            options: .regularExpression
        ) != nil {
            return false
        }
        return ["笔", "流水", "交易", "账单", "记录"].contains(where: question.contains)
    }

    private static func isListCategoriesQuery(_ question: String) -> Bool {
        if question.contains("分类支出") || question.contains("分类收入") { return false }
        return ["有哪些分类", "分类列表", "分类清单", "查看分类", "看看分类", "所有分类"]
            .contains(where: question.contains)
            || (question.contains("哪些") && question.contains("分类"))
    }

    private static func isListAccountsQuery(_ question: String) -> Bool {
        let hasAccountNoun = question.contains("账户") || question.contains("资产")
        let hasQuestion = ["有哪些", "清单", "列表", "余额", "多少", "总资产", "查看", "看看", "查"]
            .contains(where: question.contains)
        return hasAccountNoun && hasQuestion
    }

    private static func needsModelForFilteredQuery(
        _ question: String,
        categories: [Category],
        accounts: [Account]
    ) -> Bool {
        let accountNames = accounts.isEmpty
            ? ["支付宝", "微信", "银行卡", "现金"]
            : accounts.map(\.name)
        if accountNames.contains(where: { !$0.isEmpty && question.contains($0) }) {
            return true
        }
        let categoryNames = categories.map(\.name).filter { !$0.isEmpty }
        if categoryNames.contains(where: question.contains) {
            return true
        }
        let markerGroups = [
            ["只看", "仅看", "不包括", "不含", "排除", "除了"],
            ["超过", "以上", "低于", "以下", "至少", "不超过", "少于", "大于", "小于"],
            ["按标签", "标签为", "按账户", "交易方", "商户为", "商品名", "排序"],
            ["餐饮", "吃饭", "午餐", "晚餐", "早餐", "外卖", "打车", "咖啡", "奶茶", "房租", "水电", "买菜"],
        ]
        return markerGroups.contains { group in
            group.contains(where: question.contains)
        }
    }

    private static func searchKeyword(in question: String) -> String? {
        let patterns = [
            #"^\s*(?:搜索|搜一下|搜搜|查找)\s*[：:]?\s*(.+?)(?:的?(?:交易|记录|账单))?[？?。.!！]*$"#,
            #"^\s*(?:查一下|查查)\s*(.+?)的(?:交易|记录|账单)[？?。.!！]*$"#,
        ]
        for pattern in patterns {
            if let value = firstMatch(pattern, in: question)?.groups[0] {
                let keyword = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !keyword.isEmpty { return String(keyword.prefix(80)) }
            }
        }
        return nil
    }

    private static func containsComparisonWord(_ question: String) -> Bool {
        ["对比", "比较", "相比", "比", "和", "与", "跟"].contains(where: question.contains)
    }

    private static func containsMonetaryAmount(_ question: String) -> Bool {
        question.range(
            of: #"(?:[¥￥]\s*\d+(?:\.\d{1,2})?|\d+(?:\.\d{1,2})?\s*(?:元|块|块钱)|\d+\.\d{1,2})"#,
            options: .regularExpression
        ) != nil
    }

    private static func containsStrongQuestionMarker(_ question: String) -> Bool {
        ["多少", "几笔", "统计", "汇总", "合计", "情况", "怎么样", "怎样", "咋样", "如何", "吗", "？", "?"]
            .contains(where: question.contains)
    }

    private static func limit(in question: String, defaultLimit: Int, range: ClosedRange<Int>) -> Int {
        let patterns = [
            #"(?:最近|前|top|TOP|Top)\s*(\d+|[一二两三四五六七八九十]+)\s*(?:笔|条|个|项)"#,
            #"(?:最高的?|最低的?|最多的?|最少的?)\s*(\d+|[一二两三四五六七八九十]+)\s*(?:笔|条|个|项)?"#,
            #"(\d+|[一二两三四五六七八九十]+)\s*(?:个|项)?\s*(?:分类|类别)"#,
            #"(\d+|[一二两三四五六七八九十]+)\s*(?:笔|条)"#,
        ]
        for pattern in patterns {
            if let text = firstMatch(pattern, in: question)?.groups[0],
               let raw = flexibleInteger(text) {
                return min(max(raw, range.lowerBound), range.upperBound)
            }
        }
        return min(max(defaultLimit, range.lowerBound), range.upperBound)
    }

    private static func flexibleInteger(_ raw: String) -> Int? {
        if let value = Int(raw) { return value }
        let digits: [Character: Int] = [
            "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9,
        ]
        if raw == "十" { return 10 }
        if raw.hasPrefix("十"), raw.count == 2, let tail = raw.last.flatMap({ digits[$0] }) {
            return 10 + tail
        }
        if raw.count == 1, let value = raw.first.flatMap({ digits[$0] }) {
            return value
        }
        return nil
    }

    private static func flexibleDay(_ raw: String) -> Int? {
        if let value = Int(raw) { return value }
        guard let value = AssistantChineseNumberParser.integer(raw),
              value.isFinite,
              value.rounded() == value else {
            return nil
        }
        return Int(value)
    }

    private static func cleanMerchant(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(
            of: #"^(?:请帮我|麻烦帮我|帮我|请|麻烦)?(?:记一笔|记一下|记个账|记账|新增一笔|新增交易|新增账单|在|给|买|花在|用于|一笔|一下)\s*"#,
            with: "",
            options: .regularExpression
        )
        value = value.replacingOccurrences(
            of: #"\s*(?:这笔|那笔|的|呢|吧|啊|呀)$"#,
            with: "",
            options: .regularExpression
        )
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        return String(value.prefix(60))
    }

    private static func stripFollowUpWrapper(_ question: String) -> String? {
        var value = question.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = false
        while value.hasPrefix("那") {
            value.removeFirst()
            changed = true
        }
        while true {
            if let suffix = ["呢？", "呢?", "呢"].first(where: value.hasSuffix) {
                value.removeLast(suffix.count)
                changed = true
                value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                break
            }
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, changed, value != question else { return nil }
        return value
    }

    // MARK: - 安全的 UTF-16 正则辅助

    private struct RegexMatch {
        let fullRange: NSRange
        let groups: [String?]
    }

    private static func firstMatch(_ pattern: String, in text: String) -> RegexMatch? {
        allMatches(pattern, in: text).first
    }

    private static func allMatches(_ pattern: String, in text: String) -> [RegexMatch] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = text as NSString
        let matches = expression.matches(in: text, range: NSRange(location: 0, length: source.length))
        return matches.map { match in
            let groups: [String?] = (1..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                guard range.location != NSNotFound else { return nil }
                return source.substring(with: range)
            }
            return RegexMatch(fullRange: match.range(at: 0), groups: groups)
        }
    }

    private static func replace(_ range: NSRange, in text: String, with replacement: String) -> String {
        (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    private static func formatDay(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
