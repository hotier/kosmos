import Foundation

/// 工具类别：只读查询、需要确认/守卫的写入、以及不访问账本的澄清回复。
enum AssistantToolKind: String, Equatable, Sendable {
    case read
    case write
    case reply
}

struct AssistantToolParameter: Equatable, Sendable {
    let name: String
    let type: String
    let required: Bool
    let note: String

    var signatureToken: String {
        "\(name)\(required ? "" : "?")"
    }
}

/// 暴露给模型的单个工具契约。名称与 `AssistantOperationDTO.type` 一一对应，
/// 参数只是语义槽位；真正的类型、范围、金额与实体校验仍由代码完成。
struct AssistantToolSpec: Equatable, Sendable {
    let name: String
    let kind: AssistantToolKind
    let summary: String
    let parameters: [AssistantToolParameter]

    var signature: String {
        let arguments = parameters.map(\.signatureToken).joined(separator: ",")
        return "\(name)(\(arguments))"
    }

    var promptLine: String {
        let notes = parameters
            .filter { !$0.note.isEmpty }
            .map { "\($0.name)=\($0.note)" }
            .joined(separator: "；")
        let suffix = notes.isEmpty ? "" : " [\(notes)]"
        return "- \(signature)：\(summary)\(suffix)"
    }
}

/// 账本工具目录：Prompt、GBNF 语法与解析容错都从这一份契约派生，
/// 避免提示词、语法和校验器各自维护一份工具清单而漂移。
enum AssistantToolCatalog {
    private static func p(
        _ name: String,
        _ type: String,
        required: Bool = false,
        note: String = ""
    ) -> AssistantToolParameter {
        AssistantToolParameter(name: name, type: type, required: required, note: note)
    }

    static let readTools: [AssistantToolSpec] = [
        AssistantToolSpec(
            name: "query_summary",
            kind: .read,
            summary: "按时间范围汇总收入、支出、结余及各自笔数，可按收支口径筛选",
            parameters: [
                p("period", "string"),
                p("start", "yyyy-MM-dd"),
                p("end", "yyyy-MM-dd"),
                p("kind", "string", note: "expense|income|transfer|both|balance"),
            ]
        ),
        AssistantToolSpec(
            name: "query_categories",
            kind: .read,
            summary: "按分类聚合金额、笔数与占比，可按收支、分类、账户、标签、商户、关键词和金额筛选",
            parameters: [
                p("period", "string"),
                p("start", "yyyy-MM-dd"),
                p("end", "yyyy-MM-dd"),
                p("kind", "string", note: "expense|income"),
                p("category", "string"),
                p("account", "string"),
                p("tag", "string"),
                p("merchant", "string"),
                p("query", "string"),
                p("minAmount", "number"),
                p("maxAmount", "number"),
                p("limit", "number", note: "1-10"),
            ]
        ),
        AssistantToolSpec(
            name: "query_top",
            kind: .read,
            summary: "列出指定时间范围内金额最高或最低的几笔交易",
            parameters: [
                p("period", "string"),
                p("start", "yyyy-MM-dd"),
                p("end", "yyyy-MM-dd"),
                p("kind", "string", note: "expense|income"),
                p("limit", "number", note: "1-10"),
            ]
        ),
        AssistantToolSpec(
            name: "query_transactions",
            kind: .read,
            summary: "按时间、收支类型、分类、账户、标签、商户、关键词、金额区间筛选逐笔交易明细",
            parameters: [
                p("period", "string"),
                p("start", "yyyy-MM-dd"),
                p("end", "yyyy-MM-dd"),
                p("kind", "string", note: "expense|income|transfer|both"),
                p("category", "string"),
                p("account", "string"),
                p("tag", "string"),
                p("merchant", "string"),
                p("query", "string"),
                p("minAmount", "number"),
                p("maxAmount", "number"),
                p("sort", "string", note: "date_desc|amount_desc"),
                p("limit", "number", note: "1-30"),
            ]
        ),
        AssistantToolSpec(
            name: "query_monthly_trend",
            kind: .read,
            summary: "按自然月聚合时间范围内的收支趋势",
            parameters: [
                p("period", "string"),
                p("start", "yyyy-MM-dd"),
                p("end", "yyyy-MM-dd"),
                p("kind", "string", note: "expense|income"),
                p("category", "string"),
                p("account", "string"),
                p("tag", "string"),
                p("merchant", "string"),
                p("query", "string"),
                p("minAmount", "number"),
                p("maxAmount", "number"),
                p("limit", "number", note: "1-12"),
            ]
        ),
        AssistantToolSpec(
            name: "search_transactions",
            kind: .read,
            summary: "用关键词搜索商户、商品、备注、标签、分类或金额",
            parameters: [
                p("query", "string", required: true),
                p("limit", "number", note: "1-20"),
            ]
        ),
        AssistantToolSpec(
            name: "list_recent",
            kind: .read,
            summary: "列出最近若干笔交易",
            parameters: [
                p("limit", "number", note: "1-30"),
            ]
        ),
        AssistantToolSpec(
            name: "list_categories",
            kind: .read,
            summary: "列出账本中的收入与支出分类",
            parameters: []
        ),
        AssistantToolSpec(
            name: "list_accounts",
            kind: .read,
            summary: "列出账户及余额",
            parameters: []
        ),
        AssistantToolSpec(
            name: "query_budget",
            kind: .read,
            summary: "查询指定月份的预算、已支出与剩余额度",
            parameters: [
                p("period", "string"),
                p("month", "yyyy-MM"),
            ]
        ),
    ]

    static let writeTools: [AssistantToolSpec] = [
        AssistantToolSpec(
            name: "add_transaction",
            kind: .write,
            summary: "新增一笔收入或支出交易；字段完整且通过硬校验后由系统自动入账",
            parameters: [
                p("kind", "string", note: "expense|income"),
                p("amount", "number", required: true, note: "单位元"),
                p("date", "string", note: "today|yesterday|yyyy-MM-dd"),
                p("category", "string"),
                p("account", "string"),
                p("merchant", "string"),
                p("note", "string"),
            ]
        ),
        AssistantToolSpec(
            name: "update_transaction",
            kind: .write,
            summary: "修改一笔已有交易，执行前由系统向用户确认",
            parameters: [
                p("target", "object", required: true, note: "id|amount|merchant|date|query"),
                p("changes", "object", required: true, note: "amount|type|category|account|merchant|note|date"),
            ]
        ),
        AssistantToolSpec(
            name: "delete_transaction",
            kind: .write,
            summary: "删除一笔已有交易，执行前由系统向用户确认",
            parameters: [
                p("target", "object", required: true, note: "id|amount|merchant|date|query"),
            ]
        ),
        AssistantToolSpec(
            name: "set_budget",
            kind: .write,
            summary: "设置指定月份的总预算，执行前由系统向用户确认",
            parameters: [
                p("month", "yyyy-MM"),
                p("total", "number", required: true, note: "单位元"),
            ]
        ),
    ]

    static let replyTool = AssistantToolSpec(
        name: "reply",
        kind: .reply,
        summary: "只需澄清或补充信息、无法也不应调用账本工具时使用",
        parameters: [
            p("text", "string", required: true),
        ]
    )

    static let all: [AssistantToolSpec] = readTools + writeTools + [replyTool]

    static func spec(named name: String) -> AssistantToolSpec? {
        let canonical = AssistantIntentValidator.canonicalOperationType(name)
        return all.first { $0.name == canonical }
    }

    private static let writeCues = [
        "记一笔", "记一下", "记个账", "记账", "帮我记", "记录一笔", "记入", "入账",
        "新增", "添加一笔", "添加交易", "添加记录", "删掉", "删除", "移除", "删了",
        "修改", "改成", "改为", "改一下", "改下", "调整", "换分类", "换账户",
        "设置预算", "设预算", "预算设置", "预算改", "定预算",
    ]

    /// “预算”相关问题：出现预算管理动词时才装载写工具，纯预算查询仍保持只读。
    private static let budgetWriteCues = ["设置预算", "设预算", "调整预算", "改预算", "预算改", "定预算", "预算设为", "预算调到"]

    private static let readOnlyCues = [
        "多少", "几笔", "几条", "查", "统计", "汇总", "合计", "排行", "排名",
        "明细", "哪些", "哪个", "哪里", "最高", "最低", "最多", "最少", "趋势",
        "走势", "占比", "构成", "对比", "比较", "余额还剩", "还剩",
    ]

    /// 根据问题按需装载工具，避免把无关写工具交给小模型。
    static func selection(for question: String) -> [AssistantToolSpec] {
        let text = question
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasWriteCue = writeCues.contains(where: text.contains)
            || (text.contains("预算") && budgetWriteCues.contains(where: text.contains))
            || (text.contains("预算") && ["设置", "设为", "设成", "调整", "调到"].contains(where: text.contains))
        let hasReadCue = readOnlyCues.contains(where: text.contains)
        let hasAmount = AssistantChineseNumberParser.containsLedgerAmount(in: text)
        let includeWrites = hasWriteCue || (hasAmount && !hasReadCue)
        let selectedNames = Set(
            readTools.map(\.name)
                + (includeWrites ? writeTools.map(\.name) : [])
                + [replyTool.name]
        )
        return all.filter { selectedNames.contains($0.name) }
    }

    static func promptSection(for tools: [AssistantToolSpec]) -> String {
        tools.map(\.promptLine).joined(separator: "\n")
    }
}
