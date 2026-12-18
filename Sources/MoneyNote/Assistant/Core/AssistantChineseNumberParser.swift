import Foundation

/// 解析助手金额证据中的简单中文数字，并识别带货币语义的金额表达。
/// 小数金额由调用方明确拒绝自动入账，避免把“二十五块五”误当成二十五元。
enum AssistantChineseNumberParser {
    private static let numeralCharacters = "零〇一二两三四五六七八九十百千万"

    static func containsYuanAmount(in text: String) -> Bool {
        ledgerAmountRanges(in: text).contains { _, range, source in
            let prefix = source.substring(to: range.location)
            let suffix = source.substring(from: range.location + range.length)
            return hasLedgerContext(prefix: prefix, suffix: suffix)
        }
    }

    /// 同时识别阿拉伯数字和中文金额，但只把处于记录/支付语境中的表达视为账本请求。
    static func containsLedgerAmount(in text: String) -> Bool {
        ledgerAmountRanges(in: text).contains { _, range, source in
            let prefix = source.substring(to: range.location)
            let suffix = source.substring(from: range.location + range.length)
            return hasLedgerContext(prefix: prefix, suffix: suffix)
        }
    }

    static func hasFractionalYuanAmount(in text: String) -> Bool {
        if containsDecimalPointAmount(in: text) { return true }
        if text.range(
            of: #"(?:元|块钱|块)\s*半"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        let remainingYuanPattern = #"(?:元|块钱|块)\s*(?:零|[0-9零〇一二三四五六七八九十两百千万])+(?!\s*(?:\d|个|杯|瓶|份|袋|盒|碗|件|斤|克|公斤|公里|分钟|小时|秒|天|周|月|年|次|张|本|只|条|根|颗|粒|支|把|双|套|台|辆|架|部|位|名|人|头|口|盘|罐|包|箱|片|页|章|节|款|项|顿|餐|场|堆|群|对|米|厘米|毫米|千米|升|毫升|度|℃|岁|倍|折|%|[A-Za-z]))"#
        if text.range(of: remainingYuanPattern, options: .regularExpression) != nil {
            return true
        }
        return containsJiaoOrMaoAmount(in: text)
    }

    static func integer(_ raw: String) -> Double? {
        let digits: [Character: Double] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
        ]
        let units: [Character: Double] = ["十": 10, "百": 100, "千": 1_000]
        guard !raw.isEmpty else { return nil }

        var total = 0.0
        var section = 0.0
        var pendingDigit: Double?
        var lastUnit = Double.greatestFiniteMagnitude
        var sawZero = false
        var sawTenThousand = false
        var abbreviationUnit: Double?

        for (index, character) in raw.enumerated() {
            if let digit = digits[character] {
                guard pendingDigit == nil else { return nil }
                if digit == 0 {
                    guard (section > 0 || total > 0), !sawZero,
                          index + 1 < raw.count else {
                        return nil
                    }
                    sawZero = true
                    abbreviationUnit = nil
                } else {
                    pendingDigit = digit
                }
                continue
            }

            if let unit = units[character] {
                guard pendingDigit != nil || (character == "十" && section == 0),
                      unit < lastUnit else {
                    return nil
                }
                if sawZero, pendingDigit == nil { return nil }
                let multiplier = pendingDigit ?? 1
                section += multiplier * unit
                pendingDigit = nil
                lastUnit = unit
                sawZero = false
                abbreviationUnit = unit
                continue
            }

            if character == "万" {
                guard !sawTenThousand,
                      pendingDigit != nil || section > 0 else {
                    return nil
                }
                section += pendingDigit ?? 0
                guard section > 0 else { return nil }
                total += section * 10_000
                section = 0
                pendingDigit = nil
                lastUnit = 10_000
                sawTenThousand = true
                sawZero = false
                abbreviationUnit = 10_000
                continue
            }

            return nil
        }

        if let pendingDigit {
            if sawZero {
                section += pendingDigit
            } else if let abbreviationUnit, abbreviationUnit >= 100 {
                section += pendingDigit * abbreviationUnit / 10
            } else {
                section += pendingDigit
            }
        }
        let result = total + section
        return result > 0 ? result : nil
    }

    private static func ledgerAmountRanges(
        in text: String
    ) -> [(raw: String, range: NSRange, source: NSString)] {
        let patterns = [
            #"(?:[¥￥]\s*)?(?:[0-9]+(?:\.\d{1,2})?)\s*(?:块钱|元|块)"#,
            #"(?:[¥￥]\s*)?(?:[零〇一二两三四五六七八九十百千万]+)\s*(?:块钱|元|块)"#,
        ]
        let source = text as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        var matches: [(String, NSRange, NSString)] = []
        var seen = Set<String>()
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: fullRange) {
                let key = "\(match.range.location):\(match.range.length)"
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                matches.append((
                    source.substring(with: match.range),
                    match.range,
                    source
                ))
            }
        }
        return matches.sorted { $0.1.location < $1.1.location }
    }

    private static func containsDecimalPointAmount(in text: String) -> Bool {
        let patterns = [
            "(?:[0-9]+|[\(numeralCharacters)]+)\\s*点\\s*(?:[0-9]+|[\(numeralCharacters)]+)",
            "[\(numeralCharacters)]+\\s*\\.\\s*(?:[0-9]+|[\(numeralCharacters)]+)",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let source = text as NSString
            let matches = regex.matches(
                in: text,
                range: NSRange(location: 0, length: source.length)
            )
            for match in matches {
                let range = match.range(at: 0)
                let prefix = source.substring(to: range.location)
                let suffix = source.substring(from: range.location + range.length)
                if startsWithMoneyUnit(suffix) { return true }
                if hasTimePrefix(prefix) || isNonMonetarySuffix(suffix) { continue }
                return true
            }
        }
        return false
    }

    private static func containsJiaoOrMaoAmount(in text: String) -> Bool {
        let pattern =
            "(?:[0-9]+|[零〇一二两三四五六七八九十百千万]+)\\s*(?:角|毛)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return false
        }
        let source = text as NSString
        let matches = regex.matches(
            in: text,
            range: NSRange(location: 0, length: source.length)
        )
        let allowedTrailingStarts = [
            "钱", "元", "块", "整", "用", "通过", "微信", "支付宝", "现金",
            "银行卡", "付款", "支付", "买", "给", "午餐", "晚餐", "早餐",
            "午饭", "晚饭", "早饭",
        ]
        for match in matches {
            let range = match.range(at: 0)
            let prefix = source.substring(to: range.location)
            let suffix = source.substring(from: range.location + range.length)
            if prefix.range(
                of: #"(?:元|块钱|块)\s*(?:[0-9]+|[零〇一二两三四五六七八九十百千万]+)?\s*$"#,
                options: .regularExpression
            ) != nil {
                return true
            }

            let trimmedSuffix = suffix.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            if trimmedSuffix.isEmpty { return true }
            if allowedTrailingStarts.contains(where: trimmedSuffix.hasPrefix) {
                return true
            }
            guard let first = trimmedSuffix.first else { continue }
            if ["，", ",", "。", ".", "!", "！", "?", "？", ";", "；", "、", "呢", "吧", "啊", "呀", "了", "哦"]
                .contains(String(first)) {
                return true
            }
            if first.isASCII, first.isNumber {
                let remainder = trimmedSuffix.dropFirst()
                if remainder.isEmpty || ["分", "角", "毛", "块", "钱"].contains(where: {
                    remainder.hasPrefix($0)
                }) {
                    return true
                }
            } else if numeralCharacters.contains(first) {
                let remainder = trimmedSuffix.dropFirst()
                if remainder.isEmpty
                    || ["分", "角", "毛", "块", "钱"].contains(where: {
                        remainder.hasPrefix($0)
                    }) {
                    return true
                }
            }
        }
        return false
    }

    private static func startsWithMoneyUnit(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["元", "块钱", "块", "角", "毛", "分钱"].contains {
            value.hasPrefix($0)
        }
    }

    private static func hasTimePrefix(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            "上午", "下午", "中午", "凌晨", "早上", "早晨", "清晨", "晚上",
            "夜里", "昨晚", "今晚", "明晚", "今早", "明早", "傍晚",
        ].contains { value.hasSuffix($0) }
    }

    private static func isNonMonetarySuffix(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.range(
            of: #"^(?:到|至|[-~～—])\s*(?:\d+|[零〇一二两三四五六七八九十百千万]+)\s*(?:点|时|小时|分钟|秒)"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        let units = [
            "小时", "钟头", "分钟", "分", "秒", "点", "刻", "时", "个",
            "天", "日", "周", "星期", "月", "年", "次", "公里", "千米",
            "米", "厘米", "毫米", "公斤", "千克", "克", "斤", "两", "升",
            "毫升", "度", "℃", "岁", "倍", "折", "%", "版本", "章", "节",
            "页", "楼", "层", "站", "号", "款", "项", "台", "辆", "架",
            "部", "名", "位", "人", "只", "条", "根", "颗", "粒", "支",
            "把", "双", "套", "张", "本", "片",
        ]
        return units.contains { value.hasPrefix($0) }
    }

    private static func hasLedgerContext(
        prefix: String,
        suffix rawSuffix: String
    ) -> Bool {
        let trimmedSuffix = trimmingLeadingSeparators(rawSuffix)
        if trimmedSuffix.isEmpty { return true }
        if transactionCues.contains(where: prefix.contains) { return true }
        if allowedSuffixStarts.contains(where: trimmedSuffix.hasPrefix) { return true }
        if trimmedSuffix == "半" { return true }
        guard let first = trimmedSuffix.first else { return false }
        if first.isASCII, first.isNumber {
            let remainder = trimmedSuffix.drop(while: { $0.isASCII && $0.isNumber })
            return remainder.isEmpty
                || ["角", "毛", "分", "元", "块"].contains(where: remainder.hasPrefix)
        }
        if numeralCharacters.contains(first) {
            return trimmedSuffix.count == 1
                || ["角", "毛", "分"].contains(where: trimmedSuffix.hasSuffix)
        }
        return false
    }

    private static func trimmingLeadingSeparators(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: CharacterSet(
            charactersIn: " \t\r\n，,。.!！?？:：;；、"
        ))
        while let last = value.last,
              ["呢", "吧", "啊", "呀", "了", "哦"].contains(String(last)) {
            value.removeLast()
            value = value.trimmingCharacters(in: CharacterSet(
                charactersIn: " \t\r\n，,。.!！?？:：;；、"
            ))
        }
        return value
    }

    private static let transactionCues = [
        "记一笔", "记一下", "记个账", "记账", "帮我记", "新增", "记录一笔",
        "花了", "花费", "消费", "支付", "付款", "付了", "买了", "购买",
        "收入", "进账", "到账", "收到", "赚了",
    ]

    private static let allowedSuffixStarts = [
        "用", "通过", "以", "账户", "现金", "银行卡", "支付宝", "微信",
        "付款", "支付", "买", "给",
    ]
}
