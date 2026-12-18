import Foundation

// MARK: - 「场景 → 要 AI 回传的字段」目录
// 支出 / 收入 / 转账 各自该回传哪些字段、字段说明 —— prompt 由此动态拼出来。
struct BillFieldSpec {
    let key: String        // JSON 里的 key
    let type: String       // 值的类型（给人/模型看的）
    let desc: String       // 说明
}

enum BillFieldCatalog {
    /// 所有场景共用的基础字段
    private static let common: [BillFieldSpec] = [
        BillFieldSpec(key: "amount", type: "number", desc: "金额（支出负数，收入正数；转账填正数）"),
        BillFieldSpec(key: "time", type: "string", desc: "yyyy-MM-ddTHH:mm:ss（必须带时分，照抄截图的下单/支付时间）"),
        BillFieldSpec(key: "account", type: "string", desc: "付款账户（可选，如 微信 / 支付宝 / 银行卡）"),
    ]

    private static let expenseOnly: [BillFieldSpec] = [
        BillFieldSpec(key: "merchant", type: "string", desc: "商户/店铺名（必填；外卖可用平台名）"),
        BillFieldSpec(key: "productName", type: "string", desc: "商品名（可选）"),
        BillFieldSpec(key: "category", type: "string", desc: "从可选分类里选最贴近的"),
    ]

    private static let incomeOnly: [BillFieldSpec] = [
        BillFieldSpec(key: "merchant", type: "string", desc: "来源/付款方（必填，如 公司 / 张三）"),
        BillFieldSpec(key: "category", type: "string", desc: "从可选分类里选最贴近的"),
    ]

    private static let transferOnly: [BillFieldSpec] = [
        BillFieldSpec(key: "fromAccount", type: "string", desc: "转出账户"),
        BillFieldSpec(key: "toAccount", type: "string", desc: "转入账户"),
    ]

    /// 某个场景要 AI 回传的字段清单
    static func fields(for type: TxType) -> [BillFieldSpec] {
        switch type {
        case .expense:  return common + expenseOnly
        case .income:   return common + incomeOnly
        case .transfer: return [common[0], common[1]] + transferOnly   // amount, time + fromAccount/toAccount
        }
    }

    /// 该场景的 JSON 模板（一个对象的示意）
    static func jsonTemplate(for type: TxType) -> String {
        let pairs = fields(for: type).map { spec -> String in
            let placeholder: String
            switch spec.type {
            case "number": placeholder = "数字"
            case "[string]": placeholder = #"["标签"]"#
            default: placeholder = "\"文本\""
            }
            return "\"\(spec.key)\":\(placeholder)"
        }
        return "{" + (["\"type\":\"\(type.rawValue)\""] + pairs).joined(separator: ",") + "}"
    }

    /// 该场景的字段说明（编号列表）
    static func fieldDoc(for type: TxType) -> String {
        let lines = ["1. type: 必须为 \(type.rawValue)"] + fields(for: type).enumerated().map { i, spec in
            "\(i + 2). \(spec.key): \(spec.desc)"
        }
        return lines.joined(separator: "\n")
    }
}
