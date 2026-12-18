import Foundation

/// 助手请求的顶层去向。它只根据当前问题做保守路由，
/// 最终是否访问账本仍由确定性规则、结构化意图校验和执行器决定。
enum AssistantRequestRoute: Equatable, Sendable {
    case ledger
    case general
}

/// 自然语言路由与回答策略。
enum AssistantRequestRouter {
    private static let directLedgerTerms = [
        "账本", "账单", "记账", "查账", "算账", "交易记录", "流水", "收支",
        "记一笔", "记一下", "记个账", "帮我记", "新增一笔", "新增交易",
        "新增账单", "记录一笔", "删除交易", "修改交易", "设置预算", "调整预算",
        "开销", "花销", "花费", "花了", "花得", "花多少", "花多", "花少",
        "花在哪", "花哪了", "钱花", "钱都花", "钱去哪", "钱用哪",
        "余额", "攒钱", "省钱", "存钱", "花钱", "消费记录", "消费统计",
        "消费排行", "支出排行",
        "支出明细", "消费明细", "这笔钱", "那笔钱", "用来干嘛",
        "干了什么", "具体用途",
    ]

    private static let financeTerms = [
        "收入", "进账", "工资", "奖金", "支出", "开销", "花销", "花费",
        "消费", "花了", "花多少", "花多", "花少", "预算", "余额", "资产",
        "负债", "理财", "储蓄", "攒钱", "省钱", "存钱", "报销",
        "退款", "转账", "周期", "收支", "费用", "房贷", "车贷", "贷款", "还款",
    ]

    private static let domainTerms = [
        "账户", "分类", "类别", "标签", "商户", "商品", "餐饮", "吃饭",
        "早餐", "午餐", "午饭", "晚餐", "外卖", "打车", "咖啡", "奶茶", "房租",
        "水电", "学费", "医疗", "交通", "购物", "通勤", "物业", "物业费",
        "买菜", "娱乐", "宠物",
    ]

    private static let relativeTimeTerms = [
        "今天", "今日", "昨天", "昨日", "本周", "这周", "上周", "本月",
        "这个月", "上个月", "上月", "下个月", "下月", "上上个月", "今年",
        "本年", "去年",
        "最近", "近几天", "前天", "大前天", "每天", "每周", "每月", "逐月",
    ]

    private static let queryCues = [
        "多少", "几笔", "几条", "统计", "汇总", "合计", "总共", "一共",
        "排行", "排名", "top", "大额", "最大", "最贵", "最高", "最少",
        "查一下", "查看", "看看", "列一下", "有哪些", "剩多少", "花哪",
        "查询",
    ]

    private static let comparisonCues = [
        "对比", "比较", "相比", "比上", "和上月", "与上月", "跟上月", "变化",
        "趋势", "走势", "超支", "异常", "占比", "构成",
    ]

    private static let definitionalCues = [
        "是什么", "是多少", "什么是", "什么意思", "含义", "定义", "概念", "原理",
        "区别", "作用", "类型", "种类", "怎么算", "如何计算", "利率",
        "风险", "安全吗", "怎么处理", "注意事项", "注意什么", "流程", "规则",
        "条件", "需要什么", "后果",
    ]

    private static let analysisTerms = [
        "为什么", "原因", "怎么", "如何", "建议", "分析", "优化", "规划",
        "对比", "比较", "趋势", "异常", "合理", "哪几笔", "主要", "值不值",
        "能不能省", "哪里能省", "怎么省", "怎么办", "方案", "预测",
        "如果", "能多存", "会怎样", "是否超支", "走势", "变化", "花多",
        "花少", "多花了", "少花了",
        "总结", "整理", "概括", "归纳", "概述", "概况", "复盘", "点评", "评价",
        "评估", "报告", "诊断", "划算", "性价比", "值得", "值不值", "怎么看",
        "有没有问题", "有什么问题", "情况如何", "表现",
    ]

    private static let knowledgeCues = [
        "行业", "利润", "讲究", "推荐", "营养", "健康",
        "热量", "市场", "职业", "文化", "政策", "法规", "原理", "区别",
        "合同", "处理", "流程", "规则", "条件", "注意", "理论", "利息",
    ]

    private static let softKnowledgeCues = ["合理", "一般"]

    private static let domainQueryFillers = [
        "帮我", "请问", "请", "一下", "钱", "花在", "用了", "花了",
        "这笔", "那笔", "所有", "全部", "吧", "啊", "呀", "的", "了", "都",
    ]

    static func route(
        _ question: String,
        categories: [Category] = []
    ) -> AssistantRequestRoute {
        let text = question
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .general }

        let excludedCategoryNames: Set<String> = ["其他", "其他收入"]
        let categoryTerms = categories
            .map(\.name)
            .filter { $0.count >= 2 && !excludedCategoryNames.contains($0) }
        let effectiveDomainTerms = Array(
            Set(Self.domainTerms + categoryTerms)
        ).sorted { $0.count > $1.count }

        let hasLedgerAmount = AssistantChineseNumberParser.containsLedgerAmount(in: text)
        if hasLedgerAmount { return .ledger }

        let lowered = text.lowercased()
        let hasDirectLedgerTerm = directLedgerTerms.contains(where: text.contains)
        let hasFinanceTerm = financeTerms.contains(where: text.contains)
        let hasDomainTerm = effectiveDomainTerms.contains(where: text.contains)
        let hasTimeTerm = relativeTimeTerms.contains(where: text.contains)
            || text.range(
                of: #"(?:最近|近)\s*[0-9一二三四五六七八九十两几]+\s*(?:个)?(?:天|周|月|年)"#,
                options: .regularExpression
            ) != nil
            || text.range(of: #"\d{4}-\d{2}(?:-\d{2})?"#, options: .regularExpression) != nil
            || text.range(
                of: #"(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月\s*(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[日号]"#,
                options: .regularExpression
            ) != nil
            || text.range(
                of: #"(?<!\d)(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[日号](?!楼|房|线|店|门|车|单|码|机|池|型|电|衣|鞋|裤|裙|帽|袜)"#,
                options: .regularExpression
            ) != nil
            || text.range(
                of: #"(?:(?:今年|去年|明年|大前年|前年|大后年|后年)\s*|(?:\d{4}|[二〇零○一三四五六七八九]{4})\s*年\s*)?(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月"#,
                options: .regularExpression
            ) != nil
        let hasQueryCue = queryCues.contains(where: lowered.contains)
        let hasComparisonCue = comparisonCues.contains(where: text.contains)
        let hasTransactionShapeCue = ["一笔", "交易", "记录", "账单", "流水"]
            .contains(where: text.contains)
        let hasPersonalCue = (text.contains("我的") && (hasFinanceTerm || hasDomainTerm)) || [
            "我的账", "我的收入", "我的支出", "我的开销", "我的花销", "我的消费",
            "我的预算", "我的余额", "我的资产", "我的流水", "我的交易",
            "我花了", "我赚了", "我还剩", "我还有", "我欠", "我存了", "我攒了",
            "我收入", "我支出",
        ].contains(where: text.contains)
        let hasFollowUpShape = text.hasPrefix("那") || text.hasSuffix("呢")
            || text.hasSuffix("呢？") || text.hasSuffix("呢?")
        let isDefinitional = definitionalCues.contains(where: text.contains)
        let hasOwnershipContext = hasTimeTerm || hasPersonalCue
        let hasHardKnowledgeCue = knowledgeCues.contains(where: text.contains)
        let hasSoftKnowledgeCue = softKnowledgeCues.contains(where: text.contains)
        let hasKnowledgeCue = hasHardKnowledgeCue
            || (hasSoftKnowledgeCue && !hasOwnershipContext)
        let hasOwnedEvaluation = !hasHardKnowledgeCue
            && hasOwnershipContext && text.contains("合理")

        if isDefinitional && !hasLedgerAmount && !hasTimeTerm && !hasPersonalCue {
            return .general
        }

        if hasDirectLedgerTerm { return .ledger }
        if hasDomainTerm, !hasKnowledgeCue,
           isDomainScopedQuery(text, domainTerms: effectiveDomainTerms) {
            return .ledger
        }
        if hasDomainTerm,
           (hasOwnedEvaluation || (hasPersonalCue && !hasHardKnowledgeCue)) {
            return .ledger
        }
        if hasDomainTerm, hasQueryCue, !hasKnowledgeCue
            && (hasTimeTerm || hasFinanceTerm || hasPersonalCue) {
            return .ledger
        }
        if hasDomainTerm, hasComparisonCue, !hasKnowledgeCue,
           hasTimeTerm || hasFinanceTerm || hasPersonalCue {
            return .ledger
        }
        if hasTimeTerm && (
            (hasFinanceTerm && !hasKnowledgeCue)
                || (hasDomainTerm && hasQueryCue && !hasKnowledgeCue)
                || (hasQueryCue && hasTransactionShapeCue && !hasKnowledgeCue)
        ) {
            return .ledger
        }
        if hasFinanceTerm, !hasKnowledgeCue,
           hasQueryCue || hasComparisonCue || hasPersonalCue || hasFollowUpShape {
            return .ledger
        }
        return .general
    }

    /// “查一下餐饮”“物业费多少”这类短查询可以只由领域词和查询词组成；
    /// 去掉这些已知槽位后仍有行业、价格、推荐等实词时，应继续走通用回答。
    private static func isDomainScopedQuery(
        _ text: String,
        domainTerms: [String]
    ) -> Bool {
        var residual = text
        let patterns = [
            #"(?:最近|近)\s*[0-9一二三四五六七八九十两几]+\s*(?:个)?(?:天|周|月|年)"#,
            #"\d{4}-\d{2}(?:-\d{2})?"#,
            #"(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月\s*(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[日号]"#,
            #"(?<!\d)(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*[日号](?!楼|房|线|店|门|车|单|码|机|池|型|电|衣|鞋|裤|裙|帽|袜)"#,
            #"(?:(?:今年|去年|明年|大前年|前年|大后年|后年)\s*|(?:\d{4}|[二〇零○一三四五六七八九]{4})\s*年\s*)?(?:\d{1,2}|[一二两三四五六七八九十]{1,3})\s*月"#,
            #"(?:共|合计|总共|一共)\s*[0-9一二三四五六七八九十百千万两]+"#,
        ]
        for pattern in patterns {
            residual = residual.replacingOccurrences(
                of: pattern,
                with: "",
                options: .regularExpression
            )
        }

        let removable = domainTerms + financeTerms + relativeTimeTerms
            + queryCues + domainQueryFillers
        for token in removable.sorted(by: { $0.count > $1.count }) where !token.isEmpty {
            residual = residual.replacingOccurrences(
                of: token,
                with: "",
                options: .caseInsensitive
            )
        }
        let ignored = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return residual.trimmingCharacters(in: ignored).isEmpty
    }

    /// 简单事实查询保留确定性模板；综合分析或“深度思考”才把工具事实交给模型组织答案。
    static func shouldSynthesizeAnswer(
        question: String,
        readOperationCount: Int,
        completedOperationCount: Int,
        thinking: Bool
    ) -> Bool {
        guard readOperationCount > 0, completedOperationCount > 0 else { return false }
        if thinking || readOperationCount > 1 { return true }
        return analysisTerms.contains(where: question.contains)
    }
}
