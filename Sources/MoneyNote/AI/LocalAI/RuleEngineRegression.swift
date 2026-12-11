import Foundation

// MARK: - Phase 5：规则引擎回归测试
//
// 纯 Swift、无 UI 依赖，可直接在运行时（或临时入口）跑。
// 覆盖：金额（数字/¥/元/中文数字）、类型（支出/收入/转账）、
//       分类关键词、相对日期、多笔拆分。
//
// 用法：在 Debug 环境调用 RuleEngineRegression.run() 打印通过/失败统计。
// 说明：这里是「可执行断言清单」，方便接 CI 或临时挂到启动调试。

enum RuleEngineRegression {
    struct Case {
        let input: String
        let expectAmount: Double?      // nil 表示不校验
        let expectType: TxType?
        let expectCategory: String?    // 分类关键词命中（name）
        let expectCount: Int           // 期望拆出的笔数
    }

    static let cases: [Case] = [
        .init(input: "午饭25", expectAmount: -25, expectType: .expense, expectCategory: "餐饮", expectCount: 1),
        .init(input: "打车 30 元", expectAmount: -30, expectType: .expense, expectCategory: "交通", expectCount: 1),
        .init(input: "星巴克咖啡 38.5", expectAmount: -38.5, expectType: .expense, expectCategory: "餐饮", expectCount: 1),
        .init(input: "超市买东西 120", expectAmount: -120, expectType: .expense, expectCategory: "购物", expectCount: 1),
        .init(input: "收到工资 8000", expectAmount: 8000, expectType: .income, expectCategory: "工资", expectCount: 1),
        .init(input: "发工资了 12000", expectAmount: 12000, expectType: .income, expectCategory: "工资", expectCount: 1),
        .init(input: "转账给妈妈 500", expectAmount: -500, expectType: .transfer, expectCategory: nil, expectCount: 1),
        .init(input: "奶茶 15", expectAmount: -15, expectType: .expense, expectCategory: "餐饮", expectCount: 1),
        .init(input: "看病买药 88", expectAmount: -88, expectType: .expense, expectCategory: "医疗", expectCount: 1),
        .init(input: "电影票 60 元", expectAmount: -60, expectType: .expense, expectCategory: "娱乐", expectCount: 1),
        .init(input: "午饭 25，打车 30", expectAmount: nil, expectType: nil, expectCategory: nil, expectCount: 2),
        .init(input: "早饭 10 然后地铁 5 块", expectAmount: nil, expectType: nil, expectCategory: nil, expectCount: 2),
        // 中文数字
        .init(input: "午饭二十五", expectAmount: -25, expectType: .expense, expectCategory: "餐饮", expectCount: 1),
        .init(input: "打车三十", expectAmount: -30, expectType: .expense, expectCategory: "交通", expectCount: 1),
        // ¥ 符号
        .init(input: "外卖 ¥19.4", expectAmount: -19.4, expectType: .expense, expectCategory: "餐饮", expectCount: 1),
    ]

    struct Result: CustomStringConvertible {
        var passed = 0
        var failed = 0
        var details: [String] = []
        var description: String {
            "规则引擎回归：通过 \(passed) / \(passed + failed)\n" + details.joined(separator: "\n")
        }
    }

    /// 执行回归（异步，因规则引擎协议为 async）
    static func run() async -> Result {
        var result = Result()
        let ctx = LocalAIContext(categories: Category.defaults)
        let engine = RuleNLEngine()

        for c in cases {
            let bills = (try? await engine.parseText(c.input, context: ctx)) ?? []
            var ok = true
            var reasons: [String] = []

            if bills.count != c.expectCount {
                ok = false
                reasons.append("笔数 \(bills.count)≠\(c.expectCount)")
            }
            if let ea = c.expectAmount {
                // 允许 0.01 误差
                if !bills.contains(where: { $0.amount != nil && abs($0.amount! - ea) < 0.01 }) {
                    ok = false
                    reasons.append("金额 \(bills.map { $0.amount ?? 0 })≠\(ea)")
                }
            }
            if let et = c.expectType {
                if !bills.contains(where: { $0.type == et }) {
                    ok = false
                    reasons.append("类型≠\(et.rawValue)")
                }
            }
            if let ec = c.expectCategory {
                if !bills.contains(where: { ($0.category ?? "").contains(ec) }) {
                    ok = false
                    reasons.append("分类≠\(ec)")
                }
            }

            if ok {
                result.passed += 1
            } else {
                result.failed += 1
                result.details.append("  ✗ 「\(c.input)」→ \(reasons.joined(separator: "，"))")
            }
        }
        return result
    }
}
