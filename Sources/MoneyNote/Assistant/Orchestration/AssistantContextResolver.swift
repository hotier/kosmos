import Foundation

/// 解析模型输出的增量协议（`inherit: true`）：
/// 模型只需写出变化的字段和 `inherit: true`，其余查询条件从上一轮 `AssistantQueryContext` 继承。
/// 只对只读操作生效；写操作永远不会继承上一轮查询条件。
enum AssistantIntentContextResolver {
    static let inheritableTypes: Set<String> = [
        "query_summary", "query_categories", "query_top", "query_transactions",
        "query_monthly_trend", "search_transactions", "list_recent", "query_budget",
    ]

    static func resolve(
        _ envelope: AssistantIntentEnvelope,
        context: AssistantQueryContext?
    ) -> AssistantIntentEnvelope {
        var resolved = envelope
        for index in resolved.operations.indices {
            var operation = resolved.operations[index]
            guard operation.inherit == true else { continue }
            operation.inherit = nil
            guard let context, inheritableTypes.contains(operation.type) else {
                resolved.operations[index] = operation
                continue
            }
            resolved.operations[index] = merged(operation, into: context)
        }
        return resolved
    }

    /// 把 `operation` 的非空字段覆盖到上一轮查询条件上。
    static func merged(
        _ operation: AssistantOperationDTO,
        into context: AssistantQueryContext
    ) -> AssistantOperationDTO {
        let source: AssistantOperationDTO
        if let base = context.sourceOperation {
            source = base
        } else {
            source = AssistantOperationDTO(
                type: context.operationType,
                start: context.start,
                end: context.end,
                kind: context.kind,
                limit: context.limit,
                month: context.month
            )
        }

        var result = AssistantOperationDTO(type: operation.type)

        // 时间：显式 period 优先；显式 start/end 覆盖；都没有则继承上一轮范围。
        if let period = operation.period {
            result.period = period
        } else if operation.start != nil || operation.end != nil {
            result.start = operation.start ?? source.start ?? context.start
            result.end = operation.end ?? source.end ?? context.end
        } else {
            result.period = source.period
            result.start = source.start ?? context.start
            result.end = source.end ?? context.end
        }

        let sourceKind = source.kind ?? context.kind
        result.kind = operation.kind ?? sourceKind
        result.limit = operation.limit ?? source.limit ?? context.limit
        result.sort = operation.sort ?? source.sort
        result.category = operation.category ?? source.category
        result.account = operation.account ?? source.account
        result.tag = operation.tag ?? source.tag
        result.merchant = operation.merchant ?? source.merchant
        result.query = operation.query ?? source.query
        result.minAmount = operation.minAmount ?? source.minAmount
        result.maxAmount = operation.maxAmount ?? source.maxAmount
        result.month = operation.month ?? source.month ?? context.month

        // 显式切换收支类型且没指定新分类时，清掉上一轮分类，避免“支出分类 + 收入类型”冲突。
        if let explicitKind = operation.kind, let previousKind = sourceKind,
           explicitKind != previousKind, operation.category == nil {
            result.category = nil
        }

        result.amount = operation.amount
        result.note = operation.note
        result.date = operation.date
        result.target = operation.target
        result.changes = operation.changes
        result.total = operation.total
        result.text = operation.text
        result.inherit = nil
        return result
    }

    /// 给模型看的上一轮查询条件（紧凑 JSON，带长度上限）。
    static func promptContextJSON(
        _ context: AssistantQueryContext?,
        maxCharacters: Int = 360
    ) -> String {
        guard let context else { return "" }
        var payload: [String: Any] = ["operationType": context.operationType]
        if let kind = context.kind, !kind.isEmpty { payload["kind"] = kind }
        if let limit = context.limit { payload["limit"] = limit }
        if let start = context.start { payload["start"] = start }
        if let end = context.end { payload["end"] = end }
        if let month = context.month { payload["month"] = month }
        if let source = context.sourceOperation {
            var sourcePayload: [String: Any] = ["type": source.type]
            if let period = source.period { sourcePayload["period"] = period }
            if let start = source.start { sourcePayload["start"] = start }
            if let end = source.end { sourcePayload["end"] = end }
            if let kind = source.kind { sourcePayload["kind"] = kind }
            if let limit = source.limit { sourcePayload["limit"] = limit }
            if let category = source.category { sourcePayload["category"] = category }
            if let account = source.account { sourcePayload["account"] = account }
            if let tag = source.tag { sourcePayload["tag"] = tag }
            if let merchant = source.merchant { sourcePayload["merchant"] = merchant }
            if let query = source.query { sourcePayload["query"] = query }
            if let minAmount = source.minAmount { sourcePayload["minAmount"] = minAmount }
            if let maxAmount = source.maxAmount { sourcePayload["maxAmount"] = maxAmount }
            if let sort = source.sort { sourcePayload["sort"] = sort }
            if let month = source.month { sourcePayload["month"] = month }
            payload["sourceOperation"] = sourcePayload
        }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(
                  withJSONObject: payload,
                  options: [.sortedKeys]
              ),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        if text.count <= maxCharacters { return text }
        // 超长时退化为只含基础时间与类型的最小条件，保证仍是合法 JSON。
        var minimal: [String: Any] = ["operationType": context.operationType]
        if let kind = context.kind, !kind.isEmpty { minimal["kind"] = kind }
        if let start = context.start { minimal["start"] = start }
        if let end = context.end { minimal["end"] = end }
        if let month = context.month { minimal["month"] = month }
        guard let minimalData = try? JSONSerialization.data(
            withJSONObject: minimal,
            options: [.sortedKeys]
        ), let minimalText = String(data: minimalData, encoding: .utf8) else {
            return ""
        }
        return minimalText.count <= maxCharacters
            ? minimalText
            : String(minimalText.prefix(maxCharacters))
    }
}
