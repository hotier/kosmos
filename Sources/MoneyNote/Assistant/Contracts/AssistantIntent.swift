import Foundation

/// 模型或规则层输出的原始意图。只包含语义与文本槽位，不包含金额分、数据库 ID 或最终日期。
struct AssistantIntentEnvelope: Codable, Equatable, Sendable {
    var operations: [AssistantOperationDTO]
}

struct AssistantTargetDTO: Codable, Equatable, Sendable {
    var id: String?
    var amount: Double?
    var merchant: String?
    var date: String?
    var query: String?

    init(id: String? = nil, amount: Double? = nil, merchant: String? = nil,
         date: String? = nil, query: String? = nil) {
        self.id = id
        self.amount = amount
        self.merchant = merchant
        self.date = date
        self.query = query
    }
}

struct AssistantChangesDTO: Codable, Equatable, Sendable {
    var amount: Double?
    var type: String?
    var category: String?
    var account: String?
    var merchant: String?
    var note: String?
    var date: String?

    init(amount: Double? = nil, type: String? = nil, category: String? = nil,
         account: String? = nil, merchant: String? = nil, note: String? = nil,
         date: String? = nil) {
        self.amount = amount
        self.type = type
        self.category = category
        self.account = account
        self.merchant = merchant
        self.note = note
        self.date = date
    }
}

struct AssistantOperationDTO: Codable, Equatable, Sendable {
    var type: String
    var period: String?
    var start: String?
    var end: String?
    var kind: String?
    var limit: Int?
    var query: String?
    var month: String?
    var tag: String?
    var minAmount: Double?
    var maxAmount: Double?
    var sort: String?

    var amount: Double?
    var category: String?
    var account: String?
    var merchant: String?
    var note: String?
    var date: String?

    var target: AssistantTargetDTO?
    var changes: AssistantChangesDTO?
    var total: Double?
    var text: String?
    /// 模型增量协议：只填变化的字段，其余条件由系统从上一轮查询上下文补全。
    var inherit: Bool?

    init(type: String, period: String? = nil, start: String? = nil, end: String? = nil,
         kind: String? = nil, limit: Int? = nil, query: String? = nil, month: String? = nil,
         tag: String? = nil, minAmount: Double? = nil, maxAmount: Double? = nil,
         sort: String? = nil, amount: Double? = nil, category: String? = nil,
         account: String? = nil, merchant: String? = nil, note: String? = nil,
         date: String? = nil, target: AssistantTargetDTO? = nil,
         changes: AssistantChangesDTO? = nil, total: Double? = nil,
         text: String? = nil, inherit: Bool? = nil) {
        self.type = type
        self.period = period
        self.start = start
        self.end = end
        self.kind = kind
        self.limit = limit
        self.query = query
        self.month = month
        self.tag = tag
        self.minAmount = minAmount
        self.maxAmount = maxAmount
        self.sort = sort
        self.amount = amount
        self.category = category
        self.account = account
        self.merchant = merchant
        self.note = note
        self.date = date
        self.target = target
        self.changes = changes
        self.total = total
        self.text = text
        self.inherit = inherit
    }
}
