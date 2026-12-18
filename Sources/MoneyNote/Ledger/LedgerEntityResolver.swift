import Foundation

/// 实体解析结果保留歧义，调用方不得把多个候选擅自折叠成第一项。
enum LedgerEntityResolution<Value: Equatable & Sendable>: Equatable, Sendable {
    case resolved(Value)
    case ambiguous([Value])
    case notFound
}

/// 新增交易时的分类结果。即使需要回退到“其他”，也显式标记出来便于展示和测试。
enum LedgerCategoryResolution: Equatable, Sendable {
    case resolved(Category)
    case ambiguous([Category])
    case fallback(requested: String?, category: Category?)
}

/// 账本实体名称的无状态解析规则。
enum LedgerEntityResolver {
    private static let maximumAmountYuan = 100_000_000.0

    /// 归一化收支类型。文本同时包含两个类型时不猜测，直接返回 nil。
    static func txType(_ raw: String?) -> TxType? {
        guard let raw else { return nil }
        let value = normalizedText(raw)
        guard !value.isEmpty else { return nil }

        var matches: [TxType] = []
        if value == "expense" || value == "exp" || value.contains("支出") || value.contains("花费")
            || value.contains("消费") || value.contains("开销") {
            matches.append(.expense)
        }
        if value == "income" || value == "inc" || value.contains("收入") || value.contains("进账") {
            matches.append(.income)
        }
        if value == "transfer" || value == "trf" || value.contains("转账") || value.contains("转帐") {
            matches.append(.transfer)
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// 分类解析：始终遵守传入的收支类型，按 id → 精确名 → 唯一包含匹配查找。
    /// 跨类型的 id 或同名分类不会被默认接受，避免把收入分类挂到支出交易上。
    static func matchCategory(_ raw: String?, type: TxType,
                              categories: [Category]) -> LedgerEntityResolution<Category> {
        guard let raw else { return .notFound }
        let query = normalizedText(raw)
        guard !query.isEmpty else { return .notFound }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let exactRawIDMatches = categories.filter { $0.id == trimmed }
        if !exactRawIDMatches.isEmpty {
            return resolution(for: exactRawIDMatches.filter { $0.type == type })
        }

        let exactIDMatches = categories.filter { normalizedText($0.id) == query }
        if !exactIDMatches.isEmpty {
            return resolution(for: exactIDMatches.filter { $0.type == type })
        }

        let exactInType = categories.filter {
            $0.type == type && normalizedText($0.name) == query
        }
        switch resolution(for: exactInType) {
        case .resolved, .ambiguous:
            return resolution(for: exactInType)
        case .notFound:
            break
        }

        let partial = categories.filter { category in
            guard category.type == type else { return false }
            let name = normalizedText(category.name)
            guard !name.isEmpty else { return false }
            return name.contains(query) || query.contains(name)
        }
        return resolution(for: partial)
    }

    /// 新增交易使用：找不到时沿用旧逻辑回退到该类型“其他”，但结果会明确标为 fallback。
    static func categoryForNewTransaction(
        _ raw: String?, type: TxType, categories: [Category]
    ) -> LedgerCategoryResolution {
        switch matchCategory(raw, type: type, categories: categories) {
        case .resolved(let category):
            return .resolved(category)
        case .ambiguous(let candidates):
            return .ambiguous(candidates)
        case .notFound:
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            let requested = trimmed?.isEmpty == false ? trimmed : nil
            return .fallback(requested: requested, category: fallbackCategory(type: type, categories: categories))
        }
    }

    /// 执行器入口：解析分类；不存在时显式返回 fallback（通常是该类型的“其他”）。
    static func resolveCategory(
        _ raw: String?, type: TxType, categories: [Category]
    ) -> LedgerCategoryResolution {
        categoryForNewTransaction(raw, type: type, categories: categories)
    }

    static func fallbackCategory(type: TxType, categories: [Category]) -> Category? {
        let sameType = categories.filter { $0.type == type }
        return sameType.first(where: { $0.id.hasSuffix("other") })
            ?? sameType.first(where: { $0.name == "其他" || $0.name == "其他收入" })
            ?? sameType.first
    }

    /// 账户解析：id → 精确名 → 唯一包含匹配。没有默认账户，找不到由调用方决定如何澄清。
    static func matchAccount(_ raw: String?,
                             accounts: [Account]) -> LedgerEntityResolution<Account> {
        guard let raw else { return .notFound }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = normalizedText(trimmed)
        guard !query.isEmpty else { return .notFound }

        if let byID = accounts.first(where: { $0.id == trimmed }) {
            return .resolved(byID)
        }
        let exactIDMatches = accounts.filter { normalizedText($0.id) == query }
        switch resolution(for: exactIDMatches) {
        case .resolved, .ambiguous:
            return resolution(for: exactIDMatches)
        case .notFound:
            break
        }

        let exactName = accounts.filter { normalizedText($0.name) == query }
        switch resolution(for: exactName) {
        case .resolved, .ambiguous:
            return resolution(for: exactName)
        case .notFound:
            break
        }

        guard query.count >= 2 else { return .notFound }
        let partial = accounts.filter { account in
            let name = normalizedText(account.name)
            guard !name.isEmpty else { return false }
            return name.contains(query)
        }
        switch resolution(for: partial) {
        case .resolved, .ambiguous:
            return resolution(for: partial)
        case .notFound:
            break
        }

        // 截图常把“微信支付/支付宝付款/银行卡支付”作为付款方式；只在去除通用后缀
        // 后能唯一精确命中账户时回填，不把“支付宝花呗”等具体子账户误绑到上级账户。
        for suffix in ["支付", "付款"] where query.hasSuffix(suffix) {
            let stem = String(query.dropLast(suffix.count))
            guard stem.count >= 2 else { continue }
            let exactAlias = accounts.filter {
                accountBaseName(normalizedText($0.name)) == stem
                    || normalizedText($0.name) == stem
            }
            switch resolution(for: exactAlias) {
            case .resolved, .ambiguous:
                return resolution(for: exactAlias)
            case .notFound:
                continue
            }
        }

        let specificSuffixes = ["储蓄卡", "信用卡", "借记卡"]
        guard !specificSuffixes.contains(where: query.hasSuffix),
              let queryStem = genericAccountStem(query),
              queryStem != query, queryStem.count >= 2 else {
            return .notFound
        }
        let stemMatches = accounts.filter {
            accountBaseName(normalizedText($0.name)) == queryStem
        }
        return resolution(for: stemMatches)
    }

    /// 执行器入口：解析账户，不替调用方选择默认账户。
    static func resolveAccount(_ raw: String?,
                               accounts: [Account]) -> LedgerEntityResolution<Account> {
        matchAccount(raw, accounts: accounts)
    }

    /// 识别常见但尚未配置成账本账户的付款工具，避免把“白条/花呗”等静默落到默认账户。
    static func containsUnconfiguredPaymentMethodReference(
        in raw: String,
        accounts: [Account]
    ) -> Bool {
        let text = normalizedText(raw)
        let accountNames = accounts.map { normalizedText($0.name) }
        let concreteMethods = [
            "支付宝花呗", "支付宝余额宝", "微信零钱通", "微信分付", "微信月付",
            "京东白条", "云闪付", "花呗", "余额宝", "零钱通", "备用金", "借呗",
        ]
        for method in concreteMethods where text.contains(method) {
            if !accountNames.contains(where: { $0.contains(method) }) {
                return true
            }
        }

        for method in ["白条", "分付", "月付"] {
            let pattern = #"(?:使用|用|通过|从|在|拿|以|刷)?\s*"#
                + NSRegularExpression.escapedPattern(for: method)
                + #"\s*(?:支付|付款|付了|扣款)"#
            guard text.range(of: pattern, options: .regularExpression) != nil else {
                continue
            }
            if !accountNames.contains(where: { $0.contains(method) }) {
                return true
            }
        }
        return false
    }

    /// 元转分。拒绝 NaN、无穷与超出旧记账上限的金额，并避免 Double→Int 越界崩溃。
    static func cents(fromYuan value: Double) -> Int? {
        guard value.isFinite, abs(value) <= maximumAmountYuan else { return nil }
        let cents = (value * 100).rounded()
        guard cents.isFinite, abs(cents) <= maximumAmountYuan * 100 else { return nil }
        return Int(cents)
    }

    private static func resolution<Value>(for matches: [Value]) -> LedgerEntityResolution<Value> {
        switch matches.count {
        case 0: return .notFound
        case 1: return .resolved(matches[0])
        default: return .ambiguous(matches)
        }
    }

    private static func normalizedText(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "zh_CN"))
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
    }

    private static func genericAccountStem(_ normalizedName: String) -> String? {
        let genericNames: Set<String> = [
            "银行卡", "储蓄卡", "信用卡", "借记卡",
        ]
        guard !genericNames.contains(normalizedName) else { return nil }
        for suffix in ["储蓄卡", "信用卡", "借记卡", "银行卡", "账户", "卡"]
        where normalizedName.hasSuffix(suffix) {
            guard normalizedName.hasSuffix(suffix) else { continue }
            let stem = String(normalizedName.dropLast(suffix.count))
            if stem.count >= 2 { return stem }
        }
        return nil
    }

    private static func accountBaseName(_ normalizedName: String) -> String {
        for suffix in ["储蓄卡", "信用卡", "银行卡", "借记卡", "账户", "卡"] {
            guard normalizedName.hasSuffix(suffix) else { continue }
            let stem = String(normalizedName.dropLast(suffix.count))
            if stem.count >= 2 { return stem }
        }
        return normalizedName
    }
}
