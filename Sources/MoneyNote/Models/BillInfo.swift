import Foundation

// MARK: - AI 提取的账单（文字支持多笔；图片在统一出口合并为一笔）
struct BillInfo: Codable, Hashable, Sendable {
    var amount: Double?           // 支出负 / 收入正
    var time: String?             // ISO8601
    var merchant: String?         // 商户名（必填，如「悦己砂东北砂锅米线」）
    var productName: String?      // 商品名（可选，如「炸鸡柳」）
    var note: String?             // 备注（可选）
    var category: String?
    var type: TxType = .expense
    var account: String?
    var fromAccount: String?
    var toAccount: String?
    var tags: [String] = []
    var currency: String?         // ISO 4217
    var confidence: Double = 0.8
    var evidence: [CaptureEvidence] = []
    var editedFields: Set<EntryField> = []

    init(
        amount: Double? = nil,
        time: String? = nil,
        merchant: String? = nil,
        productName: String? = nil,
        note: String? = nil,
        category: String? = nil,
        type: TxType = .expense,
        account: String? = nil,
        fromAccount: String? = nil,
        toAccount: String? = nil,
        tags: [String] = [],
        currency: String? = nil,
        confidence: Double = 0.8,
        evidence: [CaptureEvidence] = [],
        editedFields: Set<EntryField> = []
    ) {
        self.amount = amount
        self.time = time
        self.merchant = merchant
        self.productName = productName
        self.note = note
        self.category = category
        self.type = type
        self.account = account
        self.fromAccount = fromAccount
        self.toAccount = toAccount
        self.tags = tags
        self.currency = currency
        self.confidence = confidence
        self.evidence = evidence
        self.editedFields = editedFields
    }

    enum CodingKeys: String, CodingKey {
        case amount, time, merchant, productName, note, category, type
        case account, fromAccount, toAccount, tags, currency, confidence
        case evidence, editedFields
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        amount = try container.decodeIfPresent(Double.self, forKey: .amount)
        time = try container.decodeIfPresent(String.self, forKey: .time)
        merchant = try container.decodeIfPresent(String.self, forKey: .merchant)
        productName = try container.decodeIfPresent(String.self, forKey: .productName)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        type = try container.decodeIfPresent(TxType.self, forKey: .type) ?? .expense
        account = try container.decodeIfPresent(String.self, forKey: .account)
        fromAccount = try container.decodeIfPresent(String.self, forKey: .fromAccount)
        toAccount = try container.decodeIfPresent(String.self, forKey: .toAccount)
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        currency = try container.decodeIfPresent(String.self, forKey: .currency)
        confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 0.8
        evidence = try container.decodeIfPresent([CaptureEvidence].self, forKey: .evidence) ?? []
        editedFields = try container.decodeIfPresent(Set<EntryField>.self, forKey: .editedFields) ?? []
    }

    mutating func markUserEdit(_ field: EntryField) {
        editedFields.insert(field)
        evidence.removeAll { $0.field == field }
    }

    // BeeCount 式容错解析
    static func from(json: [String: Any]) -> BillInfo {
        var bill = BillInfo()
        let amountValue = firstValue(in: json, keys: [
            "amount", "total", "totalAmount", "paidAmount", "actualAmount",
            "实付", "实付款", "实付金额", "最终金额", "订单金额", "合计", "总额", "总价", "金额",
        ])
        let timeValue = firstValue(in: json, keys: [
            "time", "date", "datetime", "transactionTime", "paymentTime", "payTime", "orderTime",
            "交易时间", "支付时间", "付款时间", "下单时间", "时间", "日期",
        ])
        let productValue = firstValue(in: json, keys: [
            "product_name", "productName", "product", "itemName", "item", "goods",
            "商品名称", "商品名", "商品", "项目",
        ])
        let noteValue = firstValue(in: json, keys: [
            "note", "remark", "description", "summary", "备注", "说明", "摘要",
        ])
        let merchantValue = firstValue(in: json, keys: [
            "merchant", "shop", "store", "payee", "seller",
            "商户名", "商户", "商家", "交易方", "收款方", "店铺名", "店铺",
        ])
        let categoryValue = firstValue(in: json, keys: [
            "category", "categoryName", "类别", "分类",
        ])
        let typeValue = firstValue(in: json, keys: [
            "type", "transactionType", "txType", "kind", "收支类型", "交易类型", "类型",
        ])
        let accountValue = firstValue(in: json, keys: [
            "account", "accountName", "paymentAccount", "paymentMethod", "payMethod",
            "支付账户", "付款账户", "支付方式", "付款方式", "账户名", "账户",
        ])
        let fromAccountValue = firstValue(in: json, keys: [
            "from_account", "fromAccount", "sourceAccount", "转出账户", "转出",
        ])
        let toAccountValue = firstValue(in: json, keys: [
            "to_account", "toAccount", "destinationAccount", "转入账户", "转入",
        ])
        let tagsValue = firstValue(in: json, keys: ["tags", "tag", "标签"])
        let currencyValue = firstValue(in: json, keys: ["currency", "currencyCode", "币种", "货币"])
        let confidenceValue = firstValue(in: json, keys: ["confidence", "score", "置信度", "可信度"])

        let rawAmount = rawText(amountValue)
        let rawTime = rawText(timeValue)
        let rawProductName = rawText(productValue)
        let rawNote = rawText(noteValue)
        // 小模型偶尔漏写 merchant；优先用商品名，其次用备注，避免已识别金额仍因交易方缺失而无法回填。
        let rawMerchant = rawText(merchantValue) ?? rawProductName ?? rawNote
        let rawCategory = rawText(categoryValue)
        let rawType = rawText(typeValue)
        let rawAccount = rawText(accountValue)
        let rawFromAccount = rawText(fromAccountValue)
        let rawToAccount = rawText(toAccountValue)
        let rawTags = rawText(tagsValue)
        let rawCurrency = rawText(currencyValue)

        bill.amount = parseDouble(amountValue)
        bill.time = parseTime(timeValue)
        bill.merchant = rawMerchant.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        bill.productName = rawProductName.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        bill.note = rawNote.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        bill.category = rawCategory.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        bill.type = parseType(typeValue)
        bill.account = rawAccount.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        bill.fromAccount = rawFromAccount.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        bill.toAccount = rawToAccount.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        bill.tags = parseTags(tagsValue)
        bill.currency = normalizeCurrency(rawCurrency.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        bill.confidence = parseDouble(confidenceValue) ?? 0.8
        bill.evidence = extractedEvidence(
            bill: bill,
            rawAmount: rawAmount,
            rawTime: rawTime,
            rawMerchant: rawMerchant,
            rawProductName: rawProductName,
            rawNote: rawNote,
            rawCategory: rawCategory,
            rawType: rawType,
            rawAccount: rawAccount,
            rawFromAccount: rawFromAccount,
            rawToAccount: rawToAccount,
            rawTags: rawTags,
            rawCurrency: rawCurrency
        )
        return bill
    }

    // 转 Transaction 草稿
    func toTransaction(categories: [Category], accounts: [Account], bookId: String, receiptUri: String?) -> Transaction {
        let cents = amount.map { Int((abs($0) * 100).rounded()) } ?? 0
        // 时间精确到分钟：ISO time → "yyyy-MM-dd HH:mm"；无 time 用当前时间
        let dateStr = AppDate.minute(fromISO: time) ?? AppDate.minuteString()
        let accountId = Self.matchAccount(account, accounts: accounts)
        let toAccountId = type == .transfer ? Self.matchAccount(toAccount, accounts: accounts, excluding: accountId) : nil
        // 商户名必填：AI 没给 merchant 时，退旧 note（老习惯 note 里装商户名）
        let merchantName = (merchant?.trimmingCharacters(in: .whitespaces).isEmpty == false)
            ? merchant! : (note ?? "")
        return Transaction(
            amountCents: cents,
            type: type,
            categoryId: Self.mapCategory(category, categories: categories, type: type),
            bookId: bookId,
            accountId: accountId,
            toAccountId: toAccountId,
            merchant: merchantName,
            productName: productName,
            note: note,
            date: dateStr,
            tags: tags,
            receiptUri: receiptUri
        )
    }

    static func mapCategory(_ hint: String?, categories: [Category], type: TxType) -> String {
        if type == .transfer {
            return categories.first(where: { $0.type == .transfer })?.id ?? "trf_default"
        }
        let targetType: TxType = (type == .income) ? .income : .expense
        let pool = categories.filter { $0.type == targetType }
        // 先按提示词精确匹配分类名；再走共享关键词表
        if let h = hint, let c = pool.first(where: { h.contains($0.name) || $0.name.contains(h) }) { return c.id }
        if let name = CategoryGuesser.guessName(hint ?? ""),
           let c = pool.first(where: { $0.name.contains(name) }) { return c.id }
        return pool.first(where: { $0.id.hasSuffix("other") })?.id ?? pool.first?.id ?? "exp_other"
    }

    static func matchAccount(_ hint: String?, accounts: [Account], excluding: String? = nil) -> String? {
        guard let h = hint?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty else { return nil }
        if let exact = accounts.first(where: { $0.name == h || $0.id == h }) { return exact.id }
        let candidates = accounts.filter {
            $0.id != excluding && (h.contains($0.name) || $0.name.contains(h))
        }
        return candidates.count == 1 ? candidates[0].id : nil
    }

    static func today() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private static func parseDouble(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull), !(value is Bool) else { return nil }
        if let n = value as? NSNumber {
            let double = n.doubleValue
            return double.isFinite ? double : nil
        }
        if let s = stringOf(value) {
            return parseNumberText(s)
        }
        return nil
    }

    private static func parseNumberText(_ raw: String) -> Double? {
        let text = normalizeFullWidth(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let parenthesizedNegative = text.hasPrefix("(") && text.hasSuffix(")")
        let preferred = ["实付款", "实付金额", "实付", "最终金额", "合计", "总计", "总额", "amount"]
        let lower = text.lowercased()
        var searchStart = text.startIndex
        for keyword in preferred {
            if let range = lower.range(of: keyword) {
                searchStart = text.index(text.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: range.upperBound))
                break
            }
        }
        let candidates = [String(text[searchStart...]), text]
        let pattern = #"[-+]?(?:\d[\d,]*(?:\.\d+)?|\.\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for candidate in candidates {
            let ns = candidate as NSString
            guard let match = regex.firstMatch(
                in: candidate,
                range: NSRange(location: 0, length: ns.length)
            ) else { continue }
            let token = ns.substring(with: match.range).replacingOccurrences(of: ",", with: "")
            guard var number = Double(token), number.isFinite else { continue }
            if parenthesizedNegative, number > 0 { number = -number }
            return number
        }
        return nil
    }

    private static func stringOf(_ value: Any?) -> String? {
        guard let s = value as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func firstValue(in json: [String: Any], keys: [String]) -> Any? {
        for key in keys {
            if let value = json[key], !(value is NSNull) {
                return value
            }
        }
        let normalized = json.map { (normalizedKey($0.key), $0.value) }
        for key in keys {
            let target = normalizedKey(key)
            if let match = normalized.first(where: { $0.0 == target && !($0.1 is NSNull) }) {
                return match.1
            }
        }
        return nil
    }

    private static func normalizedKey(_ key: String) -> String {
        key
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
    }

    private static func normalizeFullWidth(_ text: String) -> String {
        let mapping: [Character: Character] = [
            "０": "0", "１": "1", "２": "2", "３": "3", "４": "4",
            "５": "5", "６": "6", "７": "7", "８": "8", "９": "9",
            "．": ".", "－": "-", "＋": "+", "，": ",", "：": ":",
        ]
        return String(text.map { mapping[$0] ?? $0 })
    }

    private static func rawText(_ value: Any?) -> String? {
        if let value = value as? String {
            return stringOf(value)
        }
        if let value = value as? NSNumber, !(value is Bool) {
            return value.stringValue
        }
        if let values = value as? [Any] {
            let joined = values.compactMap { rawText($0) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ",")
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private static func extractedEvidence(
        bill: BillInfo,
        rawAmount: String?,
        rawTime: String?,
        rawMerchant: String?,
        rawProductName: String?,
        rawNote: String?,
        rawCategory: String?,
        rawType: String?,
        rawAccount: String?,
        rawFromAccount: String?,
        rawToAccount: String?,
        rawTags: String?,
        rawCurrency: String?
    ) -> [CaptureEvidence] {
        let confidence = bill.confidence.isFinite ? bill.confidence : nil
        func evidence(_ field: EntryField, _ rawText: String?) -> CaptureEvidence? {
            guard let rawText = rawText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawText.isEmpty else {
                return nil
            }
            return CaptureEvidence(
                source: .extraction,
                field: field,
                rawText: rawText,
                confidence: confidence
            )
        }

        var items: [CaptureEvidence] = []
        if let amount = bill.amount, amount.isFinite {
            let fallback = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), amount)
            if let item = evidence(.amount, rawAmount ?? fallback) { items.append(item) }
        }
        if let item = evidence(.type, rawType ?? bill.type.rawValue) { items.append(item) }
        if let item = evidence(.date, rawTime ?? bill.time) { items.append(item) }
        if let item = evidence(.merchant, rawMerchant ?? bill.merchant) { items.append(item) }
        if let item = evidence(.productName, rawProductName ?? bill.productName) { items.append(item) }
        if let item = evidence(.note, rawNote ?? bill.note) { items.append(item) }
        if let item = evidence(.category, rawCategory ?? bill.category) { items.append(item) }
        if let item = evidence(.account, rawFromAccount ?? bill.fromAccount) { items.append(item) }
        if let item = evidence(.account, rawAccount ?? bill.account) { items.append(item) }
        if let item = evidence(.toAccount, rawToAccount ?? bill.toAccount) { items.append(item) }
        if let item = evidence(.tags, rawTags ?? (bill.tags.isEmpty ? nil : bill.tags.joined(separator: ","))) {
            items.append(item)
        }
        if let item = evidence(.currency, rawCurrency ?? bill.currency) { items.append(item) }
        return CaptureEvidence.deduplicated(items)
    }

    private static func parseType(_ value: Any?) -> TxType {
        let s = (stringOf(value) ?? "").lowercased()
        if s.contains("transfer") || s.contains("转账") || s.contains("转出") || s.contains("转入") {
            return .transfer
        }
        let incomeTokens = ["income", "credit", "收入", "入账", "收款", "进账", "退款", "报销"]
        if incomeTokens.contains(where: { s.contains($0) }) { return .income }
        return .expense
    }

    private static func parseTags(_ value: Any?) -> [String] {
        if let s = value as? String {
            let separators = CharacterSet(charactersIn: ",，、;；\n")
            return s.components(separatedBy: separators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
                .filter { !$0.isEmpty }
        }
        if let array = value as? [Any] {
            return array.compactMap { rawText($0) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return []
    }

    private static func normalizeCurrency(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let up = cleaned.uppercased()
        let map = [
            "人民币": "CNY", "人民币元": "CNY", "RMB": "CNY", "CNY": "CNY",
            "元": "CNY", "¥": "CNY", "￥": "CNY",
            "美元": "USD", "美金": "USD", "$": "USD", "USD": "USD",
            "日元": "JPY", "JPY": "JPY", "欧元": "EUR", "€": "EUR", "EUR": "EUR",
            "英镑": "GBP", "£": "GBP", "GBP": "GBP",
                   "港币": "HKD", "港元": "HKD", "韩元": "KRW", "泰铢": "THB"]
        if let mapped = map[cleaned] ?? map[up] { return mapped }
        if cleaned.contains("人民币") || cleaned.contains("RMB") { return "CNY" }
        if cleaned.contains("美元") || cleaned.contains("USD") { return "USD" }
        return up.count == 3 ? up : nil
    }

    private static let timeFormatters: [DateFormatter] = {
        [
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd HH:mm Z",
            "yyyy/MM/dd HH:mm:ss",
            "yyyy/MM/dd HH:mm",
            "yyyy/MM/dd",
            "yyyy.MM.dd HH:mm:ss",
            "yyyy.MM.dd HH:mm",
            "yyyy.MM.dd",
            "yyyy年M月d日 HH:mm:ss",
            "yyyy年M月d日 HH:mm",
            "yyyy年M月d日",
            "yyyy-MM-dd",
        ].map {
            let formatter = DateFormatter()
            formatter.dateFormat = $0
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            return formatter
        }
    }()
    nonisolated(unsafe) private static let isoParser = ISO8601DateFormatter()
    nonisolated(unsafe) private static let fractionalISOParser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func parseTime(_ value: Any?) -> String? {
        guard let raw = stringOf(value) else { return nil }
        let s = normalizeFullWidth(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = isoParser.date(from: s) ?? fractionalISOParser.date(from: s) {
            return isoParser.string(from: d)
        }
        for formatter in timeFormatters {
            if let d = formatter.date(from: s) { return isoParser.string(from: d) }
        }
        // 有些模型会在时间末尾追加星期或备注，只取最前面的日期时间片段。
        let pattern = #"(\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}日?(?:[ T]\d{1,2}:\d{2}(?::\d{2})?(?:\s*(?:Z|[+-]\d{2}:?\d{2}))?)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else {
            return nil
        }
        let prefix = (s as NSString).substring(with: match.range)
        if let d = isoParser.date(from: prefix) ?? fractionalISOParser.date(from: prefix) {
            return isoParser.string(from: d)
        }
        for formatter in timeFormatters {
            if let d = formatter.date(from: prefix) { return isoParser.string(from: d) }
        }
        return nil
    }
}
