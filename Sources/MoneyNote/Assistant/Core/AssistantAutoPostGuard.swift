import Foundation

enum AssistantAutoPostRejection: Equatable, Sendable {
    case missingAmount
    case ambiguousAmount
    case notAffirmative
    case ambiguousDirection
    case unsupportedDate
    case question
    case notRecordIntent
    case unsupportedTransactionType
    case unconfiguredAccount
}

enum AssistantAutoPostDecision: Equatable, Sendable {
    case allowed(AssistantOperationDTO)
    case rejected(AssistantAutoPostRejection)
}

/// 自动新增交易前的最后一道纯规则守卫：当前消息必须提供唯一、肯定的金额证据，
/// 日期必须可确定，模型给出的关键字段会按用户原话和确定性规则回填。
/// 它不读取账本，也不产生副作用。
enum AssistantAutoPostGuard {
    static func allows(
        _ operation: AssistantOperationDTO,
        question: String,
        sourceIsRule: Bool,
        now: Date,
        categories: [Category],
        accounts: [Account]
    ) -> Bool {
        if case .allowed = decision(
            operation,
            question: question,
            sourceIsRule: sourceIsRule,
            now: now,
            categories: categories,
            accounts: accounts
        ) {
            return true
        }
        return false
    }

    static func decision(
        _ operation: AssistantOperationDTO,
        question: String,
        sourceIsRule: Bool,
        now: Date,
        categories: [Category],
        accounts: [Account]
    ) -> AssistantAutoPostDecision {
        let normalized = normalizedQuestion(question)
        guard !normalized.isEmpty else { return .rejected(.notRecordIntent) }

        let unsupportedTransactionCues = [
            "退款", "退费", "退货", "退回", "冲正", "转账",
        ]
        if unsupportedTransactionCues.contains(where: normalized.contains) {
            return .rejected(.unsupportedTransactionType)
        }
        if containsUnconfiguredPaymentMethod(
            in: normalized,
            accounts: accounts
        ) {
            return .rejected(.unconfiguredAccount)
        }
        if containsNegation(in: normalized) {
            return .rejected(.notAffirmative)
        }
        let hardRefusalCues = [
            "如果", "要是", "假设", "假如", "万一", "本来", "原本", "以前", "曾经",
            "过去", "打算", "准备", "预计", "预估", "估算", "大概", "可能", "也许",
            "会不会", "想买", "没买", "没花", "不是", "并非", "并没有", "预约", "预订",
            "明天", "后天", "大后天", "明早", "明晚", "明晨", "明儿",
            "下周", "下星期", "下礼拜", "下个星期", "下个礼拜",
            "下个月", "下月", "下下个月", "下下月", "明年", "后年", "下一年",
            "暂不", "暂时不", "不要了", "不用了", "取消了",
        ]
        if hardRefusalCues.contains(where: normalized.contains) {
            return .rejected(.notAffirmative)
        }
        if normalized.range(
            of: #"(?:不要|不需要|不用|取消|算了|别记|不记)\s*[。.!！?？]*$"#,
            options: .regularExpression
        ) != nil {
            return .rejected(.notAffirmative)
        }
        if containsUnsupportedTemporalExpression(in: normalized) {
            return .rejected(.unsupportedDate)
        }

        let resolvedDate: String?
        switch AssistantDatePhraseParser.resolution(in: normalized, now: now) {
        case .none:
            resolvedDate = nil
        case .invalid, .multiple:
            return .rejected(.unsupportedDate)
        case .valid(let day, _, _, _):
            if day > todayString(now: now) {
                return .rejected(.unsupportedDate)
            }
            resolvedDate = day
        }

        if containsApproximateAmountCue(in: normalized)
            || containsMultipleAmountClauses(in: normalized) {
            return .rejected(.ambiguousAmount)
        }
        if AssistantChineseNumberParser.hasFractionalYuanAmount(in: normalized) {
            return .rejected(.ambiguousAmount)
        }

        let questionCues = [
            "多少钱", "多少", "几笔", "几个", "几条", "几天", "几次", "几元", "几块",
            "几毛", "哪", "吗", "？", "?", "什么", "为什么", "怎么", "如何", "怎样",
            "怎么样", "咋样", "是否", "能否", "能不能", "可不可以", "该不该", "要不要",
            "好不好", "行不行", "合适吗", "合适不", "算不算",
            "看看", "看一下", "查一下", "查查", "查看", "查询", "查账", "搜索", "搜一下",
            "统计", "合计", "一共", "总额", "列表",
            "明细", "详情", "最高", "最低", "最近", "排行", "排名", "对比", "比较",
            "建议", "分析", "合理", "值不值", "贵不贵",
        ]
        if questionCues.contains(where: normalized.contains)
            || normalized.hasPrefix("查")
            || normalized.hasPrefix("搜") {
            return .rejected(.question)
        }

        guard let amount = operation.amount, amount.isFinite, amount > 0 else {
            return .rejected(.missingAmount)
        }
        let userAmounts = amountEvidence(in: normalized)
        guard !userAmounts.isEmpty else {
            return .rejected(.missingAmount)
        }
        guard userAmounts.contains(where: { abs($0 - amount) < 0.005 }) else {
            return .rejected(.missingAmount)
        }
        if isLikelyNonMonetaryUnitMention(in: normalized, amounts: userAmounts) {
            return .rejected(.notRecordIntent)
        }

        let incomeCues = [
            "收入", "进账", "到账", "收到", "收款", "赚了", "工资", "奖金", "收益",
        ]
        let expenseCues = [
            "花了", "花费", "消费", "支付", "付款", "付了", "买了", "购买", "用了",
            "支出", "开销", "花销",
        ]
        let mentionsIncome = incomeCues.contains(where: normalized.contains)
        let mentionsExpense = expenseCues.contains(where: normalized.contains)
        if mentionsIncome && mentionsExpense {
            return .rejected(.ambiguousDirection)
        }
        let expectedKind = mentionsIncome ? "income" : "expense"
        let explicitWriteCues = [
            "记一笔", "记一下", "记个账", "记账", "帮我记", "新增一笔", "新增交易",
            "新增账单", "记录一笔", "入账",
        ]
        let hasExplicitWrite = explicitWriteCues.contains(where: normalized.contains)
        let strongRecordCues = [
            "花了", "花费", "消费", "支付", "付款", "付了", "买了", "购买", "收入",
            "进账", "到账", "收到", "工资", "奖金", "收款", "赚了", "记录",
        ]
        let hasStrongRecordCue = strongRecordCues.contains(where: normalized.contains)

        if !hasExplicitWrite {
            let evaluationCues = [
                "太贵", "好贵", "很贵", "真贵", "这么贵", "有点贵", "偏贵", "较贵",
                "贵了", "不贵", "好便宜", "太便宜", "很便宜", "真便宜", "有点便宜",
                "偏便宜", "便宜了", "太高", "太低", "好低", "划算", "值得", "评价",
                "一般", "通常", "均价", "价格", "好喝", "好吃", "好看", "耐用",
                "性能", "利率", "合同", "注意", "处理", "流程", "规则", "政策", "法律",
            ]
            if evaluationCues.contains(where: normalized.contains) {
                return .rejected(.notRecordIntent)
            }
        }

        let reparsed = AssistantRuleIntentParser.parse(
            normalized,
            now: now,
            categories: categories,
            accounts: accounts
        )
        let candidate: AssistantOperationDTO?
        if let reparsed,
           reparsed.operations.count == 1,
           let operation = reparsed.operations.first,
           operation.type == "add_transaction",
           let candidateAmount = operation.amount,
           userAmounts.contains(where: { abs($0 - candidateAmount) < 0.005 }) {
            candidate = operation
        } else {
            candidate = nil
        }

        if hasUnexplainedAdditionalAmountTokens(in: normalized, candidate: candidate) {
            return .rejected(.ambiguousAmount)
        }

        if sourceIsRule, candidate == nil {
            return .rejected(.notRecordIntent)
        }
        guard hasExplicitWrite || hasStrongRecordCue || candidate != nil else {
            return .rejected(.notRecordIntent)
        }
        if candidate == nil {
            let uniqueAmounts = Set(userAmounts.map { Int(($0 * 100).rounded()) })
            if uniqueAmounts.count > 1 {
                return .rejected(.ambiguousAmount)
            }
        }

        var canonical = AssistantOperationDTO(
            type: "add_transaction",
            kind: expectedKind,
            amount: candidate?.amount ?? amount,
            category: AssistantRuleIntentParser.deterministicCategoryHint(
                in: normalized,
                categories: categories,
                kind: expectedKind
            ),
            account: candidate?.account
                ?? AssistantRuleIntentParser.deterministicAccountHint(
                    in: normalized,
                    accounts: accounts,
                    now: now
                ),
            date: resolvedDate
        )
        if let requestedAccount = canonical.account {
            switch LedgerEntityResolver.matchAccount(
                requestedAccount,
                accounts: accounts
            ) {
            case .resolved(let account):
                canonical.account = account.name
            case .ambiguous, .notFound:
                return .rejected(.unconfiguredAccount)
            }
        }
        let inferred = inferredMerchant(
            from: normalized,
            resolvedDate: resolvedDate
        )
        if let merchant = candidate?.merchant,
           let cleaned = cleaningMerchant(
               merchant,
               originalQuestion: normalized,
               resolvedDate: resolvedDate
           ) {
            canonical.merchant = preservingParticleSuffix(
                in: cleaned,
                preferred: inferred
            )
        } else {
            canonical.merchant = inferred
        }
        return .allowed(canonical)
    }

    static func amountEvidence(in raw: String) -> [Double] {
        guard !AssistantChineseNumberParser.hasFractionalYuanAmount(in: raw) else {
            return []
        }
        var text = raw
        let removalPatterns = [
            #"\d{4}-\d{1,2}-\d{1,2}"#,
            #"(?:\d{4}\s*年\s*)?\d{1,2}\s*月\s*\d{1,2}\s*[日号]"#,
            #"(?:[二〇零○一三四五六七八九]{4}\s*年\s*)?[一二两三四五六七八九十]{1,3}\s*月\s*[一二两三四五六七八九十]{1,3}\s*[日号]"#,
            #"(?<![\d年月第])\d{1,2}\s*[日号]"#,
            #"(?<![\d年月第])[一二两三四五六七八九十]{1,3}\s*[日号]"#,
            #"第\s*(?:\d+|[一二两三四五六七八九十]+)\s*(?:笔|条|个|项)"#,
        ]
        for pattern in removalPatterns {
            text = text.replacingOccurrences(
                of: pattern,
                with: " ",
                options: .regularExpression
            )
        }

        var amounts: [Double] = []
        let arabic = try? NSRegularExpression(
            pattern: #"(?<![\d.+−-])(?:[¥￥]\s*)?(\d+(?:\.\d{1,2})?)\s*(元|块钱|块)?"#
        )
        if let arabic {
            let source = text as NSString
            let fullRange = NSRange(location: 0, length: source.length)
            for match in arabic.matches(in: text, range: fullRange) {
                guard let value = Double(source.substring(with: match.range(at: 1))) else {
                    continue
                }
                let matched = source.substring(with: match.range)
                let hasUnit = match.range(at: 2).location != NSNotFound
                let hasCurrency = matched.contains("¥") || matched.contains("￥")
                if hasUnit || hasCurrency
                    || (isAtMessageEnd(match.range, in: source)
                        && !isAttachedToModelToken(match.range, in: source)) {
                    amounts.append(value)
                }
            }
        }

        var chineseText = text
        for wrapper in [
            "记一笔", "记一下", "记个账", "新增一笔", "记录一笔", "一笔", "一下",
        ] {
            chineseText = chineseText.replacingOccurrences(of: wrapper, with: " ")
        }
        let chinese = try? NSRegularExpression(
            pattern: #"(?<![\d零〇一二两三四五六七八九十百千万+−-])(?:[¥￥]\s*)?([零〇一二两三四五六七八九十百千万]+)\s*(元|块钱|块)?"#
        )
        if let chinese {
            let source = chineseText as NSString
            let fullRange = NSRange(location: 0, length: source.length)
            for match in chinese.matches(in: chineseText, range: fullRange) {
                let rawNumber = source.substring(with: match.range(at: 1))
                guard let value = AssistantChineseNumberParser.integer(rawNumber) else {
                    continue
                }
                let matched = source.substring(with: match.range)
                let hasUnit = match.range(at: 2).location != NSNotFound
                let hasCurrency = matched.contains("¥") || matched.contains("￥")
                if hasUnit || hasCurrency
                    || (isAtMessageEnd(match.range, in: source)
                        && !isAttachedToModelToken(match.range, in: source)) {
                    amounts.append(value)
                }
            }
        }
        return amounts
    }

    private static func containsNegation(in text: String) -> Bool {
        let pattern = #"(?:(?:没有|没|尚未|未|不要|不用|不需要|不能|不可以|无法|没法|并未|并没有|(?<![特分区告级类性差识])别(?!的|墅|致|样)|勿|莫)(?:帮我|给我|再|打算|准备)?[^，,。.!！?？]{0,32}|不(?:帮我|给我|再|打算|准备|想要|想|要)?)(?:购买|买了|买|花费|花了|花|消费|支付|付款|付|记账|记录|记|新增|入账|收入|收到|收|进账|到账|赚|退款|转账)"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func containsUnconfiguredPaymentMethod(
        in text: String,
        accounts: [Account]
    ) -> Bool {
        LedgerEntityResolver.containsUnconfiguredPaymentMethodReference(
            in: text,
            accounts: accounts
        )
    }

    private static func containsApproximateAmountCue(in text: String) -> Bool {
        let cues = [
            "大约", "大概", "差不多", "左右", "上下", "至少", "最多", "超过",
            "不超过", "不低于", "以下", "以上", "还是", "或者", "可能", "也许",
            "预计", "预估",
        ]
        if cues.contains(where: text.contains) { return true }
        if text.range(
            of: #"约\s*(?:[¥￥]?\s*)?(?:[0-9零〇一二两三四五六七八九十]|或)"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        if text.range(
            of: #"(?:\d+|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)?\s*(?:到|至|[-~～—/])\s*(?:\d+|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        if text.range(
            of: #"(?<!\d)(?:\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万]+)\s*(?:到|至)\s*(?:\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万]+)(?!\d)"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        if text.range(
            of: #"(?<![\d-])(?:\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万]+)\s*[-~～—–]\s*(?:\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)?\s*(?:[。.!！?？]|呢|吧|啊|呀)?$"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        return text.range(
            of: #"(?<=\d)[,，]\d{1,2}(?!\d)"#,
            options: .regularExpression
        ) != nil
    }

    private static func containsMultipleAmountClauses(in text: String) -> Bool {
        let patterns = [
            #"(?:元|块钱|块|¥|￥)\s*(?:还是|或者|或|和|、|，|,|/)\s*[^。！!？?]{0,12}?(?:\d+|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)"#,
            #"(?:元|块钱|块)\s*[,，；;、]\s*[^。！!？?]{0,12}?(?:花了|消费|支付|付款|打车|午餐|晚餐|早餐|买了|买|收入)[^。！!？?]{0,12}?(?:\d+|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)"#,
            #"(?<![A-Za-z\d-])(?:\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万]+)\s*[,，；;、]\s*[^。！!？?]{1,16}?(?:\d+|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)?\s*(?:[。.!！?？]|呢|吧|啊|呀)?$"#,
        ]
        return patterns.contains {
            text.range(of: $0, options: .regularExpression) != nil
        }
    }

    private static func containsUnsupportedTemporalExpression(in text: String) -> Bool {
        let cues = [
            "上上个月", "上上月", "上个月", "上月", "本月", "这个月", "上周", "本周",
            "这周", "上星期", "上个星期", "上礼拜", "上个礼拜", "下星期",
            "下礼拜", "下个星期",
            "下个礼拜", "下周", "今年", "本年", "去年", "明年", "前年", "每月",
            "每周", "每天", "逐月", "昨晚", "明早", "明晚", "明晨", "明儿",
            "最近", "今晚", "今早", "昨夜", "月初", "月底", "上旬", "中旬",
            "下旬", "后年", "下一年", "下个月", "下月", "下下个月", "下下月",
            "周末", "以后", "之后",
        ]
        if cues.contains(where: text.contains) { return true }
        let patterns = [
            #"(?:\d+|[零〇一二两三四五六七八九十百千万几半]+)\s*(?:个)?(?:工作日|天|日|周|星期|礼拜|月(?:份)?|年)\s*(?:以前|之后|以后|之前|后|前)"#,
            #"(?:\d+|[零〇一二两三四五六七八九十百千万几半]+)\s*(?:个)?号\s*(?:以后|之后|以前|之前)"#,
            #"\d{4}-\d{1,2}-\d{1,2}\s*(?:以前|之后|以后|之前|后|前)"#,
            #"再过\s*(?:\d+|[零〇一二两三四五六七八九十百千万几半]+)\s*(?:个)?(?:工作日|天|日|周|星期|礼拜|月(?:份)?|年)"#,
            #"(?:周|星期|礼拜)[一二三四五六日天]"#,
            #"(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月(?!\s*(?:\d|[一二两三四五六七八九十]))"#,
        ]
        return patterns.contains {
            text.range(of: $0, options: .regularExpression) != nil
        }
    }

    private static func normalizedQuestion(_ raw: String) -> String {
        raw
            .precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .replacingOccurrences(
                of: #"(?<=\d),(?=\d{3}(?!\d))"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct AmountToken {
        let raw: String
        let value: Double
        let location: Int
        let length: Int
    }

    private static func hasUnexplainedAdditionalAmountTokens(
        in text: String,
        candidate: AssistantOperationDTO?
    ) -> Bool {
        let tokens = explicitAmountTokens(in: text)
        guard tokens.count > 1 else { return false }
        guard let candidate,
              let amount = candidate.amount else {
            return true
        }
        guard let matchedIndex = tokens.firstIndex(where: {
            abs($0.value - amount) < 0.005
        }) else {
            return true
        }
        let extras = tokens.enumerated()
            .filter { $0.offset != matchedIndex }
            .map(\.element)
        guard let merchant = candidate.merchant, !merchant.isEmpty else {
            return true
        }
        return extras.contains { token in
            let isChineseBrandToken = !token.raw.contains("¥")
                && !token.raw.contains("￥")
                && token.raw.range(
                    of: #"\d"#,
                    options: .regularExpression
                ) == nil
            return !isChineseBrandToken || !merchant.hasPrefix(token.raw)
        }
    }

    private static func explicitAmountTokens(in text: String) -> [AmountToken] {
        let source = text as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        let patterns = [
            #"(?:[¥￥]\s*)?\d+(?:\.\d{1,2})?\s*(?:块钱|元|块)"#,
            #"(?:[¥￥]\s*)?[零〇一二两三四五六七八九十百千万]+\s*(?:块钱|元|块)"#,
            #"[¥￥]\s*\d+(?:\.\d{1,2})?"#,
            #"[¥￥]\s*[零〇一二两三四五六七八九十百千万]+"#,
        ]
        var result: [AmountToken] = []
        var seen = Set<String>()
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: fullRange) {
                let key = "\(match.range.location):\(match.range.length)"
                guard !seen.contains(key) else { continue }
                let end = match.range.location + match.range.length
                if result.contains(where: {
                    $0.location <= match.range.location
                        && $0.location + $0.length >= end
                }) {
                    continue
                }
                seen.insert(key)
                let raw = source.substring(with: match.range)
                let digits = raw
                    .replacingOccurrences(of: #"(块钱|元|块|[¥￥])"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let value = Double(digits) ?? AssistantChineseNumberParser.integer(digits)
                guard let value, value.isFinite, value > 0 else { continue }
                result.append(AmountToken(
                    raw: raw,
                    value: value,
                    location: match.range.location,
                    length: match.range.length
                ))
            }
        }
        return result.sorted { $0.location < $1.location }
    }

    private static func todayString(now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return String(
            format: "%04d-%02d-%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0
        )
    }

    private static func cleaningMerchant(
        _ merchant: String,
        originalQuestion: String,
        resolvedDate: String?
    ) -> String? {
        var value = merchant
        if let resolvedDate,
           let expression = AssistantDatePhraseParser.expressions(
               in: originalQuestion
           ).first(where: { $0.day == resolvedDate }) {
            value = value.replacingOccurrences(of: expression.raw, with: "")
        }
        value = value.replacingOccurrences(
            of: #"^(?:那[\s，,]*)?(?:请帮我|麻烦帮我|帮我|给我|帮忙|请|麻烦)?(?:记一笔|记一下|记个账|记账|新增一笔|新增交易|新增账单|记录一笔)\s*"#,
            with: "",
            options: .regularExpression
        )
        value = value.trimmingCharacters(in: CharacterSet(
            charactersIn: " \t\r\n，,。.!！?？:：;；、"
        ))
        let genericFlowLabels = [
            "收入", "进账", "到账", "收到", "收款", "工资", "奖金", "收益",
            "支出", "消费", "花费", "开销",
        ]
        if genericFlowLabels.contains(value) { return nil }
        return value.isEmpty ? nil : String(value.prefix(60))
    }

    private static func preservingParticleSuffix(
        in merchant: String,
        preferred: String?
    ) -> String {
        guard let preferred,
              preferred.count > merchant.count,
              preferred.hasPrefix(merchant),
              preferred.dropFirst(merchant.count).allSatisfy({
                  ["呢", "吧", "啊", "呀", "了", "哦"].contains(String($0))
              }) else {
            return merchant
        }
        return preferred
    }

    private static func inferredMerchant(
        from text: String,
        resolvedDate: String?
    ) -> String? {
        let trimCharacters = CharacterSet(
            charactersIn: " \t\r\n，,。.!！?？:：;；、"
        )
        let conversationalParticles: Set<Character> = ["呢", "吧", "啊", "呀", "了", "哦"]
        var trailingParticles = ""
        for character in text.trimmingCharacters(in: .whitespacesAndNewlines).reversed() {
            guard conversationalParticles.contains(character) else { break }
            trailingParticles.insert(character, at: trailingParticles.startIndex)
        }

        var value = text
        if let resolvedDate,
           let expression = AssistantDatePhraseParser.expressions(
               in: text
           ).first(where: { $0.day == resolvedDate }) {
            value = value.replacingOccurrences(of: expression.raw, with: " ")
        }
        value = value.replacingOccurrences(
            of: #"(?:^那[\s，,]*)?(?:请帮我|麻烦帮我|帮我|给我|帮忙|请|麻烦)?(?:记一笔|记一下|记个账|记账|新增一笔|新增交易|新增账单|记录一笔)"#,
            with: " ",
            options: .regularExpression
        )
        value = value.trimmingCharacters(in: trimCharacters)
        let verbPattern = #"(?:购买了?|买了?|花了|花费了?|消费了?|用了|付了|支付了?|支出|收入|进账|到账|收到|收款|工资|奖金|收益|赚了)"#
        let amountPatterns = [
            verbPattern + #"\s*[¥￥]?\s*\d+(?:\.\d{1,2})?\s*(?:元|块钱|块)?"#,
            verbPattern + #"\s*[¥￥]?\s*[零〇一二两三四五六七八九十百千万]+\s*(?:元|块钱|块)?"#,
            #"[¥￥]\s*(?:\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)?"#,
            #"(?:\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)"#,
        ]
        for pattern in amountPatterns {
            value = value.replacingOccurrences(
                of: pattern,
                with: " ",
                options: .regularExpression
            )
        }
        value = value.trimmingCharacters(in: trimCharacters)
        if !trailingParticles.isEmpty, value.hasSuffix(trailingParticles) {
            value.removeLast(trailingParticles.count)
            value = value.trimmingCharacters(in: trimCharacters)
        }
        value = value.replacingOccurrences(
            of: #"^(?:[¥￥]\s*)?(?:\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万]+)$"#,
            with: "",
            options: .regularExpression
        )
        value = value.trimmingCharacters(in: trimCharacters)
        let genericFlowLabels = [
            "收入", "进账", "到账", "收到", "收款", "工资", "奖金", "收益",
            "支出", "消费", "花费", "开销",
        ]
        if genericFlowLabels.contains(value) { return nil }
        return value.isEmpty ? nil : String(value.prefix(60))
    }

    private static func isAttachedToModelToken(
        _ range: NSRange,
        in source: NSString
    ) -> Bool {
        guard range.location > 0 else { return false }
        let prefix = source.substring(to: range.location)
        guard let immediate = prefix.unicodeScalars.last else { return false }
        if isASCIILetter(immediate) { return true }
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count < prefix.count, let last = trimmed.unicodeScalars.last else {
            return false
        }
        return isASCIILetter(last)
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func isAtMessageEnd(_ range: NSRange, in source: NSString) -> Bool {
        let end = range.location + range.length
        guard end <= source.length else { return false }
        let trailing = source.substring(from: end)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。.!！?？,，;；)）"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "呢吧啊呀了哦"))
        return trailing.isEmpty
    }

    private static func isLikelyNonMonetaryUnitMention(
        in text: String,
        amounts: [Double]
    ) -> Bool {
        guard amounts.count == 1 else { return false }
        let amountUnitPatterns = [
            #"(?:\d+|[一二两三四五六七八九十百千万]+)\s*块(?!钱|[\s，,。.!！?？；;、给付微支银现账用通]|$)"#,
            #"(?<![零〇一二两三四五六七八九十百千万])[一二两三四五六七八九]元(?![\s，,。.!！?？；;、给付微支银现账用通]|$)"#,
            #"(?:\d+|[零〇一二两三四五六七八九十百千万]+)\s*(?:元|块钱|块)\s*(?:店|超市|商店|便利店|小卖部|百货)"#,
            #"(?:吃|喝|拿|切|取|要|送|含|加|买)(?:了)?\s*(?:\d+|[一二两三四五六七八九十百千万]+)\s*(?:块|份|片|只|个)"#,
        ]
        return amountUnitPatterns.contains {
            text.range(of: $0, options: .regularExpression) != nil
        }
    }
}
