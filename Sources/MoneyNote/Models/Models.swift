import Foundation

// MARK: - 记账类型
/// 交易类型：支出 / 收入 / 转账
enum TxType: String, Codable, CaseIterable, Identifiable, Sendable {
    case expense   // 支出
    case income    // 收入
    case transfer  // 转账

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .expense: return "支出"
        case .income: return "收入"
        case .transfer: return "转账"
        }
    }

    var symbolName: String {
        switch self {
        case .expense: return "arrow.up.right"
        case .income: return "arrow.down.left"
        case .transfer: return "arrow.left.arrow.right"
        }
    }

    /// 是否计入收支统计（转账不计入）
    var affectsBalance: Bool { self != .transfer }
}

// MARK: - 分类
/// 记账分类。内置分类不可删除。
struct Category: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var type: TxType
    var icon: String
    var builtin: Bool

    static let defaults: [Category] = [
        .init(id: "exp_food", name: "餐饮", type: .expense, icon: "fork.knife", builtin: true),
        .init(id: "exp_transport", name: "交通", type: .expense, icon: "car.fill", builtin: true),
        .init(id: "exp_shopping", name: "购物", type: .expense, icon: "bag.fill", builtin: true),
        .init(id: "exp_housing", name: "居住", type: .expense, icon: "house.fill", builtin: true),
        .init(id: "exp_fun", name: "娱乐", type: .expense, icon: "gamecontroller.fill", builtin: true),
        .init(id: "exp_medical", name: "医疗", type: .expense, icon: "cross.case.fill", builtin: true),
        .init(id: "exp_education", name: "教育", type: .expense, icon: "book.fill", builtin: true),
        .init(id: "exp_other", name: "其他", type: .expense, icon: "ellipsis.circle.fill", builtin: true),
        .init(id: "inc_salary", name: "工资", type: .income, icon: "banknote.fill", builtin: true),
        .init(id: "inc_bonus", name: "奖金", type: .income, icon: "gift.fill", builtin: true),
        .init(id: "inc_invest", name: "理财", type: .income, icon: "chart.line.uptrend.xyaxis", builtin: true),
        .init(id: "inc_other", name: "其他收入", type: .income, icon: "ellipsis.circle.fill", builtin: true),
        .init(id: "trf_default", name: "转账", type: .transfer, icon: "arrow.left.arrow.right", builtin: true),
    ]
}

// MARK: - 账户
/// 资金账户。余额由初始余额 + 关联交易聚合得出（Store 计算）。
struct Account: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var icon: String
    /// 初始余额（分，本币）
    var initialBalanceCents: Int = 0
    /// 币种（ISO 4217）
    var currency: String = "CNY"
    /// 对基准币（CNY）的汇率，1 单位本币 = exchangeRate 元 CNY；默认 1
    var exchangeRate: Double = 1.0

    static let defaults: [Account] = [
        .init(id: "acc_cash", name: "现金", icon: "banknote", initialBalanceCents: 0),
        .init(id: "acc_card", name: "银行卡", icon: "creditcard", initialBalanceCents: 0),
        .init(id: "acc_alipay", name: "支付宝", icon: "a.circle", initialBalanceCents: 0),
        .init(id: "acc_wechat", name: "微信", icon: "b.circle", initialBalanceCents: 0),
    ]
}

// MARK: - 账本
/// 多账本：生活账 / 旅行账 等，各账本独立隔离流水与预算。
struct Book: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var icon: String
    var currency: String = "CNY"

    static let defaults: [Book] = [
        .init(id: "book_daily", name: "日常账本", icon: "house.fill"),
    ]
}

// MARK: - 预算
/// 预算：按账本 + 月份设定总额，可选按分类细分。
struct Budget: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var bookId: String
    /// "YYYY-MM"；空字符串表示对所有月份生效
    var month: String
    /// 总额上限（分）；0 表示不限
    var totalCents: Int
    /// 分类预算：categoryId -> 上限（分）
    var categoryCents: [String: Int] = [:]
}

// MARK: - 一笔交易
struct Transaction: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    /// 金额（分，恒为正）。方向由 type 决定。
    var amountCents: Int
    var type: TxType
    var categoryId: String
    var bookId: String = "book_daily"
    var accountId: String?
    var toAccountId: String?      // 仅转账
    /// 商户名（**必填**，如「悦己砂东北砂锅米线」）。旧数据没有 → 空串（由 note 兜底显示）。
    var merchant: String = ""
    /// 商品名（可选，如「炸鸡柳」）。
    var productName: String?
    /// 备注（可选，自由文本）。
    var note: String?
    /// "YYYY-MM-DD"
    var date: String
    var tags: [String] = []
    var receiptUri: String?
    var createdAt: TimeInterval = Date().timeIntervalSince1970

    // —— 对齐「账单详情」的扩展字段 ——
    /// 优惠金额（分，正数）
    var discountCents: Int = 0
    /// 优惠类型（如「满减」「优惠券」；nil = 未选择）
    var discountType: String? = nil
    /// 优惠时间（"yyyy-MM-dd HH:mm"；nil = 未设置）
    var discountTime: String? = nil
    /// 优惠备注
    var discountNote: String? = nil
    /// 退款/返现金额（分，正数）
    var refundCents: Int = 0
    /// 退款/返现账户
    var refundAccountId: String? = nil
    /// 退款/返现时间（"yyyy-MM-dd HH:mm"；nil = 未设置）
    var refundTime: String? = nil
    /// 退款/返现备注
    var refundNote: String? = nil
    /// 分期：分几个月（nil = 不分期）
    var installmentMonths: Int? = nil
    /// 关联的周期规则 id（自动记一笔）
    var recurringRuleId: String? = nil
    /// 记录地点
    var location: String? = nil
    /// 是否报销
    var isReimbursable: Bool = false
    /// 不计收支（不参与收支统计）
    var excludeFromIncome: Bool = false
    /// 不计预算（不参与预算统计）
    var excludeFromBudget: Bool = false

    /// 用于列表展示的主标题：优先商户名，其次商品名，再退旧 note。
    var merchantOrNote: String {
        if !merchant.isEmpty { return merchant }
        if let p = productName, !p.isEmpty { return p }
        return note ?? ""
    }

    /// memberwise init（自定义 init(from:) 后 Swift 不再合成，手动补回）
    init(id: String = UUID().uuidString, amountCents: Int, type: TxType, categoryId: String,
         bookId: String = "book_daily", accountId: String? = nil, toAccountId: String? = nil,
         merchant: String = "", productName: String? = nil, note: String? = nil,
         date: String, tags: [String] = [], receiptUri: String? = nil,
         createdAt: TimeInterval = Date().timeIntervalSince1970,
         discountCents: Int = 0, discountType: String? = nil, discountTime: String? = nil, discountNote: String? = nil,
         refundCents: Int = 0, refundAccountId: String? = nil, refundTime: String? = nil, refundNote: String? = nil,
         installmentMonths: Int? = nil,
         recurringRuleId: String? = nil, location: String? = nil,
         isReimbursable: Bool = false, excludeFromIncome: Bool = false, excludeFromBudget: Bool = false) {
        self.id = id
        self.amountCents = amountCents
        self.type = type
        self.categoryId = categoryId
        self.bookId = bookId
        self.accountId = accountId
        self.toAccountId = toAccountId
        self.merchant = merchant
        self.productName = productName
        self.note = note
        self.date = date
        self.tags = tags
        self.receiptUri = receiptUri
        self.createdAt = createdAt
        self.discountCents = discountCents
        self.discountType = discountType
        self.discountTime = discountTime
        self.discountNote = discountNote
        self.refundCents = refundCents
        self.refundAccountId = refundAccountId
        self.refundTime = refundTime
        self.refundNote = refundNote
        self.installmentMonths = installmentMonths
        self.recurringRuleId = recurringRuleId
        self.location = location
        self.isReimbursable = isReimbursable
        self.excludeFromIncome = excludeFromIncome
        self.excludeFromBudget = excludeFromBudget
    }

    /// 带符号金额（支出负、收入正、转账 0）
    var signedCents: Int {
        switch type {
        case .expense: return -abs(amountCents)
        case .income: return abs(amountCents)
        case .transfer: return 0
        }
    }

    var signPrefix: String {
        switch type {
        case .expense: return "-"
        case .income: return "+"
        case .transfer: return ""
        }
    }

    // 容错解码：新增字段（merchant/productName 等）旧存档没有 → 用默认值，不失败。
    enum CodingKeys: String, CodingKey {
        case id, amountCents, type, categoryId, bookId, accountId, toAccountId
        case merchant, productName, note, date, tags, receiptUri, createdAt
        case discountCents, discountType, discountTime, discountNote
        case refundCents, refundAccountId, refundTime, refundNote
        case installmentMonths, recurringRuleId
        case location, isReimbursable, excludeFromIncome, excludeFromBudget
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        amountCents = try c.decodeIfPresent(Int.self, forKey: .amountCents) ?? 0
        type = try c.decodeIfPresent(TxType.self, forKey: .type) ?? .expense
        categoryId = try c.decodeIfPresent(String.self, forKey: .categoryId) ?? "exp_other"
        bookId = try c.decodeIfPresent(String.self, forKey: .bookId) ?? "book_daily"
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
        toAccountId = try c.decodeIfPresent(String.self, forKey: .toAccountId)
        merchant = try c.decodeIfPresent(String.self, forKey: .merchant) ?? ""
        productName = try c.decodeIfPresent(String.self, forKey: .productName)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        receiptUri = try c.decodeIfPresent(String.self, forKey: .receiptUri)
        createdAt = try c.decodeIfPresent(TimeInterval.self, forKey: .createdAt) ?? Date().timeIntervalSince1970
        discountCents = try c.decodeIfPresent(Int.self, forKey: .discountCents) ?? 0
        discountType = try c.decodeIfPresent(String.self, forKey: .discountType)
        discountTime = try c.decodeIfPresent(String.self, forKey: .discountTime)
        discountNote = try c.decodeIfPresent(String.self, forKey: .discountNote)
        refundCents = try c.decodeIfPresent(Int.self, forKey: .refundCents) ?? 0
        refundAccountId = try c.decodeIfPresent(String.self, forKey: .refundAccountId)
        refundTime = try c.decodeIfPresent(String.self, forKey: .refundTime)
        refundNote = try c.decodeIfPresent(String.self, forKey: .refundNote)
        installmentMonths = try c.decodeIfPresent(Int.self, forKey: .installmentMonths)
        recurringRuleId = try c.decodeIfPresent(String.self, forKey: .recurringRuleId)
        location = try c.decodeIfPresent(String.self, forKey: .location)
        isReimbursable = try c.decodeIfPresent(Bool.self, forKey: .isReimbursable) ?? false
        excludeFromIncome = try c.decodeIfPresent(Bool.self, forKey: .excludeFromIncome) ?? false
        excludeFromBudget = try c.decodeIfPresent(Bool.self, forKey: .excludeFromBudget) ?? false
    }

    // 保留合成 encode（只需写 init(from:)，encode 自动合成）
}
