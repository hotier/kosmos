import Foundation

/// 综合分析前的确定性事实补全：
/// 若模型/规则只生成了明细类只读查询（如 query_transactions），
/// 在进入执行器前补上同范围、同筛选、同收支类型的 query_summary 与 query_categories，
/// 让综合回答拿到由代码算好的合计、笔数与占比，而不是让模型自己从明细行里做算术。
enum AssistantSynthesisEnricher {
    private static let readTypes: Set<String> = [
        "query_summary", "query_categories", "query_top", "query_transactions",
        "query_monthly_trend", "search_transactions", "list_recent",
        "list_categories", "list_accounts", "query_budget",
    ]

    private static let scopeExcludedTypes: Set<String> = [
        "list_recent", "list_categories", "list_accounts", "query_budget",
    ]

    static func enrich(
        _ operations: [AssistantOperationDTO],
        question: String,
        thinking: Bool
    ) -> [AssistantOperationDTO] {
        guard !operations.isEmpty,
              operations.allSatisfy({ readTypes.contains($0.type) }) else {
            return operations
        }
        let hasSummary = operations.contains { $0.type == "query_summary" }
        let hasCategories = operations.contains { $0.type == "query_categories" }
        guard !hasSummary || !hasCategories else { return operations }
        guard let base = scopeSource(in: operations) else { return operations }

        var additions: [AssistantOperationDTO] = []
        // 汇总接口不支持明细筛选条件；带筛选的查询只补分类统计，避免给出错误口径的合计。
        if !hasSummary, !hasStoredFilters(base) {
            additions.append(makeSummary(from: base))
        }
        if !hasCategories, base.kind != "transfer" {
            additions.append(makeCategories(from: base))
        }
        guard !additions.isEmpty else { return operations }
        return additions + operations
    }

    /// 选择一个带有明确时间范围、可代表本轮查询口径的操作作为聚合基准。
    private static func scopeSource(in operations: [AssistantOperationDTO]) -> AssistantOperationDTO? {
        let candidates = operations.filter { operation in
            !scopeExcludedTypes.contains(operation.type)
                && (operation.period != nil
                    || operation.start != nil
                    || operation.end != nil
                    || operation.month != nil)
        }
        return candidates.first { operation in
            ["query_transactions", "search_transactions", "query_top",
             "query_monthly_trend", "query_summary", "query_categories"].contains(operation.type)
        } ?? candidates.first
    }

    private static func hasStoredFilters(_ operation: AssistantOperationDTO) -> Bool {
        operation.category != nil || operation.account != nil || operation.tag != nil
            || operation.merchant != nil || operation.query != nil
            || operation.minAmount != nil || operation.maxAmount != nil
    }

    private static func makeSummary(from base: AssistantOperationDTO) -> AssistantOperationDTO {
        let kind: String
        switch base.kind {
        case "income": kind = "income"
        case "transfer": kind = "transfer"
        case "both", "all": kind = "both"
        default: kind = "expense"
        }
        return AssistantOperationDTO(
            type: "query_summary",
            period: base.period,
            start: base.start,
            end: base.end,
            kind: kind,
            query: base.query,
            tag: base.tag,
            minAmount: base.minAmount,
            maxAmount: base.maxAmount,
            category: base.category,
            account: base.account,
            merchant: base.merchant
        )
    }

    private static func makeCategories(from base: AssistantOperationDTO) -> AssistantOperationDTO {
        let kind = base.kind == "income" ? "income" : "expense"
        return AssistantOperationDTO(
            type: "query_categories",
            period: base.period,
            start: base.start,
            end: base.end,
            kind: kind,
            limit: 10,
            query: base.query,
            tag: base.tag,
            minAmount: base.minAmount,
            maxAmount: base.maxAmount,
            category: base.category,
            account: base.account,
            merchant: base.merchant
        )
    }
}
