import Foundation
@preconcurrency import Vision
import UIKit
import NaturalLanguage
import os

// MARK: - 规则 + 自然语言引擎（全设备兜底）
//
// 零模型、零网络、零下载，任何设备开箱可用。
// 文本路径：NaturalLanguage 分词/词性 + 正则 + 中文数字/相对日期解析。
// 图片路径：Vision OCR → 文本 → 复用文本解析。
//
// 定位：MiniCPM-V / 系统模型不可用时的最后一道保障。准确率不如模型，但绝不缺席。

struct RuleNLEngine: LocalAIEngine {
    var kind: LocalEngineUsed { .rule }

    func isAvailable() async -> Bool { true }

    // MARK: - 文本解析
    func parseText(_ text: String, context: LocalAIContext) async throws -> [BillInfo] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 多笔拆分：按常见分隔（，。；; 换行 以及「然后/还有/另外」）切句子，逐句解析
        let segments = Self.splitSegments(trimmed)
        var bills: [BillInfo] = []
        for seg in segments {
            if let bill = parseSingle(seg, context: context) {
                bills.append(bill)
            }
        }
        // 单句兜底：整句再试一次
        if bills.isEmpty, let bill = parseSingle(trimmed, context: context) {
            bills.append(bill)
        }
        return bills
    }

    // MARK: - 图片解析：OCR → 账单截图专用提取
    func parseImage(_ image: UIImage, context: LocalAIContext) async throws -> [BillInfo] {
        let ocr = try await Self.ocr(image: image)
        diagLog("RuleEngine", "OCR 全文(\(ocr.count)字):\n\(ocr.prefix(1500))")
        let bill = Self.extractBillFromScreenshot(ocr, context: context)
        diagLog("RuleEngine", "截图提取结果: \(bill.map { "金额=\($0.amount ?? 0) 商户=\($0.note ?? "-") 分类=\($0.category ?? "-") 日期=\($0.time ?? "-")" } ?? "无")")
        return bill.map { [$0] } ?? []
    }

    // MARK: - 账单/支付截图专用提取（OCR 全屏文字 → 1 笔）
    // 通用规则，不依赖固定布局：优先取「实付/合计/付款」等关键词旁的金额，排除电话/订单号/优惠。
    static func extractBillFromScreenshot(_ text: String, context: LocalAIContext) -> BillInfo? {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let joined = lines.joined(separator: "\n")

        // 1) 找“最终支付/扣费”关键词旁的金额（各 App 通用）
        let payKeywords = ["实付款", "实付", "实际支付", "实际付款", "付款金额", "支付金额", "支付成功",
                           "已支付", "应付", "待付款", "合计", "总计", "订单金额", "支付",
                           "扣费", "扣款", "消费", "交易金额", "订单总价", "实收"]
        var amount: Double?
        for kw in payKeywords {
            let p1 = "\(kw)[^0-9\\-]{0,8}[-¥￥]?\\s*([0-9]+(?:\\.[0-9]{1,2})?)"
            if let v = firstMatch(joined, pattern: p1, group: 1), let d = Double(v), d > 0, d < 100000 {
                amount = d; break
            }
        }
        // 1b) 独立的带符号金额行（如公交扣费「-1.60」「- ¥1.60」），单独成行且是唯一金额时采纳
        if amount == nil {
            for line in lines {
                if let d = firstMatch(line, pattern: "^[-¥￥\\s]*([0-9]+\\.[0-9]{1,2})$", group: 1),
                   let v = Double(d), v > 0, v < 5000 {
                    amount = v; break
                }
            }
        }
        // 2) 退化：全屏所有“¥数字”，取最大的合理值（<5000）
        if amount == nil {
            let all = allMatches(joined, pattern: "[-¥￥]\\s*([0-9]+(?:\\.[0-9]{1,2})?)", group: 1)
                .compactMap { Double($0) }.filter { $0 > 0 && $0 < 5000 }
            amount = all.max()
        }
        guard let finalAmount = amount else { return nil }

        var bill = BillInfo()
        bill.amount = -abs(finalAmount)
        bill.type = .expense
        bill.note = extractMerchant(from: lines)
        bill.category = guessCategoryForScreenshot(joined)
        bill.time = extractDateFromScreenshot(joined, now: context.now)
        bill.confidence = 0.6
        return bill
    }

    // 商户：优先顶部含“店/商家/餐厅”等或第一行有意义的中文短行；排除金额/电话/地址关键词
    static func extractMerchant(from lines: [String]) -> String? {
        let skipWords = ["订单", "支付", "金额", "合计", "实付", "电话", "地址", "收货", "备注",
                         "发票", "时间", "配送", "打包", "优惠", "红包", "退款", "客服", "号码"]
        for line in lines.prefix(12) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.isEmpty { continue }
            if s.rangeOfCharacter(from: .decimalDigits) != nil { continue }    // 含数字跳过
            if s.contains("¥") || s.contains("￥") { continue }
            if skipWords.contains(where: { s.contains($0) }) { continue }
            let chinese = s.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
            if chinese >= 2 && s.count <= 20 { return s }
        }
        return nil
    }

    static func guessCategoryForScreenshot(_ text: String) -> String? {
        // 复用关键词表；外卖/餐饮场景常见词
        let rules: [(keys: [String], name: String)] = [
            (["外卖", "餐", "饭", "米线", "奶茶", "咖啡", "火锅", "砂锅", "炸鸡", "饮品", "食品", "吃"], "餐饮"),
            (["打车", "地铁", "公交", "加油", "停车", "出行", "网约车", "高铁"], "交通"),
            (["超市", "商场", "网购", "淘宝", "京东", "拼多多", "旗舰店"], "购物"),
            (["房租", "水电", "物业", "电费", "水费", "燃气"], "居住"),
            (["电影", "游戏", "演出", "会员", "娱乐"], "娱乐"),
            (["医院", "药", "医", "挂号"], "医疗"),
        ]
        for r in rules where r.keys.contains(where: { text.contains($0) }) { return r.name }
        return nil
    }

    static func extractDateFromScreenshot(_ text: String, now: Date) -> String {
        // 找 yyyy-MM-dd / yyyy年M月d日 / MM-dd 等
        let patterns = ["(\\d{4})[-/年.](\\d{1,2})[-/月.](\\d{1,2})"]
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p) {
                let r = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
                if let r, r.numberOfRanges >= 4,
                   let yR = Range(r.range(at: 1), in: text), let mR = Range(r.range(at: 2), in: text), let dR = Range(r.range(at: 3), in: text),
                   let y = Int(text[yR]), let m = Int(text[mR]), let d = Int(text[dR]) {
                    var comps = DateComponents(); comps.year = y; comps.month = m; comps.day = d
                    if let date = Calendar.current.date(from: comps) {
                        let f = ISO8601DateFormatter(); return f.string(from: date)
                    }
                }
            }
        }
        let f = ISO8601DateFormatter(); return f.string(from: now)
    }

    // 多匹配辅助
    static func allMatches(_ text: String, pattern: String, group: Int) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ms = re.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return ms.compactMap { m in
            guard m.numberOfRanges > group, let r = Range(m.range(at: group), in: text) else { return nil }
            return String(text[r])
        }
    }

    // MARK: - 单句 → 一笔账单
    private func parseSingle(_ raw: String, context: LocalAIContext) -> BillInfo? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        guard let amount = Self.extractAmount(s) else { return nil }
        var bill = BillInfo()
        let type = Self.detectType(s, amount: amount)
        bill.type = type
        // 按类型归正符号：支出负、收入正、转账负（下游 toTransaction 取绝对值）
        switch type {
        case .income: bill.amount = abs(amount)
        default:      bill.amount = -abs(amount)
        }
        bill.note = Self.extractNote(s)
        bill.category = Self.guessCategory(s)
        bill.time = Self.extractDate(s, now: context.now)
        bill.confidence = 0.55          // 规则引擎置信度偏低，提示用户核对
        return bill
    }

    // MARK: - 金额抽取（含中文数字 / ¥ / 元 / 块 / 毛）
    static func extractAmount(_ s: String) -> Double? {
        // 优先「数字 + 元/块/¥」；其次裸数字；再中文数字
        let patterns = [
            "(?:¥|￥)\\s*([0-9]+(?:\\.[0-9]{1,2})?)",
            "([0-9]+(?:\\.[0-9]{1,2})?)\\s*(?:元|块钱|块|毛|rmb|RMB)",
            "([0-9]+(?:\\.[0-9]{1,2})?)",
        ]
        for p in patterns {
            if let v = firstMatch(s, pattern: p, group: 1), let d = Double(v) {
                return -abs(d)          // 默认支出
            }
        }
        // 中文数字：如「午饭二十五」「打车三十」
        if let zh = extractChineseNumber(s) {
            return -abs(zh)
        }
        return nil
    }

    // MARK: - 类型判定
    static func detectType(_ s: String, amount: Double) -> TxType {
        if s.contains("转账") || s.contains("转给") || s.contains("转入") { return .transfer }
        let incomeWords = ["收到", "收入", "工资", "发的", "入账", "报销", "退款", "返现", "红包"]
        if incomeWords.contains(where: { s.contains($0) }) { return .income }
        return .expense
    }

    // MARK: - 备注抽取（去掉金额/时间后的主体，≤15字）
    static func extractNote(_ s: String) -> String? {
        var t = s
        // 去掉金额片段、常见动词、时间词
        let noise = ["收到", "转账", "转给", "花了", "花", "付了", "付", "买了", "买", "元", "块", "块钱", "¥", "￥", "rmb", "RMB"]
        for n in noise { t = t.replacingOccurrences(of: n, with: " ") }
        // 去纯数字
        t = t.replacingOccurrences(of: "[0-9]+(\\.[0-9]{1,2})?", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        return String(t.prefix(15))
    }

    // MARK: - 分类猜测（复用一个轻量关键词表；最终由 BillInfo.mapCategory 兜底）
    static func guessCategory(_ s: String) -> String? {
        let rules: [(keys: [String], name: String)] = [
            (["早饭", "午饭", "晚饭", "餐", "吃", "饭", "外卖", "咖啡", "奶茶", "饮料", "火锅"], "餐饮"),
            (["打车", "地铁", "公交", "加油", "停车", "高铁", "机票", "车费", "网约车"], "交通"),
            (["超市", "商场", "网购", "衣服", "鞋", "淘宝", "京东", "购物"], "购物"),
            (["房租", "水电", "物业", "电费", "水费", "燃气"], "居住"),
            (["电影", "游戏", "演出", "娱乐", "唱歌", "KTV"], "娱乐"),
            (["医院", "药", "看病", "体检", "挂号"], "医疗"),
            (["书", "学费", "培训", "课程", "教育"], "教育"),
            (["工资", "薪"], "工资"),
            (["奖金", "红包"], "奖金"),
            (["理财", "利息", "分红", "基金"], "理财"),
        ]
        for r in rules where r.keys.contains(where: { s.contains($0) }) {
            return r.name
        }
        return nil
    }

    // MARK: - 日期抽取
    static func extractDate(_ s: String, now: Date) -> String {
        let cal = Calendar.current
        let dayFmt = DateFormatter(); dayFmt.dateFormat = "yyyy-MM-dd"
        let isoFmt = ISO8601DateFormatter()

        // 明确日期 yyyy-MM-dd / yyyy/MM/dd / M月d日
        let exactPatterns = ["(\\d{4})[-/年](\\d{1,2})[-/月](\\d{1,2})"]
        for p in exactPatterns {
            if let re = try? NSRegularExpression(pattern: p) {
                let r = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
                if let r, r.numberOfRanges >= 4,
                   let yR = Range(r.range(at: 1), in: s),
                   let mR = Range(r.range(at: 2), in: s),
                   let dR = Range(r.range(at: 3), in: s),
                   let y = Int(s[yR]), let m = Int(s[mR]), let d = Int(s[dR]) {
                    var comps = DateComponents()
                    comps.year = y; comps.month = m; comps.day = d
                    if let date = cal.date(from: comps) { return isoFmt.string(from: date) }
                }
            }
        }

        // 相对日
        var base = now
        if s.contains("昨天") { base = cal.date(byAdding: .day, value: -1, to: now) ?? now }
        else if s.contains("前天") { base = cal.date(byAdding: .day, value: -2, to: now) ?? now }
        else if s.contains("明天") { base = cal.date(byAdding: .day, value: 1, to: now) ?? now }

        // 时段推断
        var hour = cal.component(.hour, from: base)
        if s.contains("早上") || s.contains("早晨") { hour = 9 }
        else if s.contains("上午") { hour = 10 }
        else if s.contains("中午") { hour = 12 }
        else if s.contains("下午") { hour = 15 }
        else if s.contains("晚") || s.contains("夜") { hour = 19 }

        var comps = cal.dateComponents([.year, .month, .day], from: base)
        comps.hour = hour
        comps.minute = 0
        comps.second = 0
        if let date = cal.date(from: comps) { return isoFmt.string(from: date) }
        return isoFmt.string(from: now)
    }

    // MARK: - 中文数字解析（0–9999 + 小数「点」）
    static func extractChineseNumber(_ s: String) -> Double? {
        let digits: [Character: Int] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
                                        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
        // 截取含中文数字的最长片段
        let chars = Array(s)
        var current = 0, section = 0, result = 0, seen = false
        var decimal: Double? = nil
        var afterPoint = false
        var pointValue = 0.0, pointScale = 0.1

        for ch in chars {
            if ch == "点" { afterPoint = true; continue }
            if afterPoint {
                if let d = digits[ch] { pointValue += Double(d) * pointScale; pointScale /= 10; seen = true }
                continue
            }
            if let d = digits[ch] {
                current = d; seen = true
            } else if let u = units[ch] {
                seen = true
                if current == 0 { current = 1 }
                section += current * u
                current = 0
            } else if ch == "万" {
                result += (section + current) * 10000
                section = 0; current = 0
            } else {
                // 遇非数字字符：刷新累计
                if seen { section += current; current = 0 }
            }
        }
        if !seen { return nil }
        section += current
        result += section
        var total = Double(result)
        if pointValue > 0 { total += pointValue; decimal = pointValue }
        _ = decimal
        return total > 0 ? total : nil
    }

    // MARK: - 多笔拆分
    static func splitSegments(_ text: String) -> [String] {
        // 先按强分隔切
        let hardSeps = CharacterSet(charactersIn: "，,。；;\n")
        let parts = text.components(separatedBy: hardSeps)
        // 再按连接词切（然后 / 还有 / 另外 / 以及）
        let connectors = ["然后", "还有", "另外", "以及"]
        var result: [String] = []
        for p in parts {
            var sub = [p]
            for c in connectors {
                sub = sub.flatMap { $0.components(separatedBy: c) }
            }
            result.append(contentsOf: sub)
        }
        return result
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Vision OCR（与旧实现一致，抽出复用）
    static func ocr(image: UIImage) async throws -> String {
        guard let cg = image.cgImage else { throw AIError.invalidImage }
        return try await withCheckedThrowingContinuation { cont in
            // 只允许 resume 一次，避免 double-resume 崩溃
            let resumed = OSAllocatedUnfairLock(initialState: false)
            @Sendable func finish(_ result: Result<String, Error>) {
                let first = resumed.withLock { r -> Bool in
                    if r { return false }
                    r = true
                    return true
                }
                guard first else { return }
                cont.resume(with: result)
            }
            let req = VNRecognizeTextRequest { request, error in
                if let error { finish(.failure(error)); return }
                let obs = request.results as? [VNRecognizedTextObservation] ?? []
                let lines = obs.compactMap { $0.topCandidates(1).first?.string }
                finish(.success(lines.joined(separator: "\n")))
            }
            req.recognitionLanguages = ["zh-Hans", "en-US"]
            req.recognitionLevel = .accurate
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do { try handler.perform([req]) }
                catch { finish(.failure(error)) }
            }
        }
    }

    // MARK: - 正则辅助
    static func firstMatch(_ text: String, pattern: String, group: Int) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let r = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        guard let r, r.numberOfRanges > group,
              let range = Range(r.range(at: group), in: text) else { return nil }
        return String(text[range])
    }
}
