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

    private struct NormalizedRegion: Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        init?(rect: CGRect) {
            let x = Double(rect.minX)
            let y = Double(rect.minY)
            let width = Double(rect.width)
            let height = Double(rect.height)
            guard x.isFinite, y.isFinite, width.isFinite, height.isFinite,
                  x >= 0, y >= 0, width > 0, height > 0,
                  x + width <= 1, y + height <= 1 else {
                return nil
            }
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    private struct CaptureLine: Sendable {
        let rawText: String
        let trimmedText: String
        let lineNumber: Int
        let normalizedRegion: NormalizedRegion?

        init(rawText: String, lineNumber: Int, region: CGRect? = nil) {
            self.rawText = rawText
            self.trimmedText = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            self.lineNumber = lineNumber
            self.normalizedRegion = region.flatMap { NormalizedRegion(rect: $0) }
        }

        var locator: CaptureLocator {
            if let normalizedRegion {
                return .normalizedRegion(
                    x: normalizedRegion.x,
                    y: normalizedRegion.y,
                    width: normalizedRegion.width,
                    height: normalizedRegion.height
                )
            }
            return .textLine(lineNumber)
        }
    }

    private struct RegexMatch {
        let fullText: String
        let groupTexts: [String]

        func group(_ index: Int) -> String? {
            if index == 0 { return fullText }
            guard index > 0, index <= groupTexts.count else { return nil }
            let value = groupTexts[index - 1]
            return value.isEmpty ? nil : value
        }
    }

    private struct AmountMatch {
        let value: Double
        let rawText: String
        let locator: CaptureLocator?
        let keyword: String?
    }

    private struct DateDetail {
        let value: String
        let rawText: String?
        let isDefault: Bool
    }

    func isAvailable() async -> Bool { true }

    func parseImage(_ image: UIImage, context: LocalAIContext) async throws -> [BillInfo] {
        #if DEBUG
        let trace = DebugAITraceStore.shared.begin(
            kind: .imageBill,
            modelID: "rule-nl",
            stage: .inference
        )
        #endif
        do {
        try Task.checkCancellation()
        let lines: [CaptureLine]
        do {
            lines = try await Self.recognizeLines(image: image)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
        try Task.checkCancellation()
        let ocr = lines.map(\.trimmedText).joined(separator: "\n")
        diagLog("RuleEngine", "OCR 全文(\(ocr.count)字):\n\(ocr.prefix(1500))", category: .ai)
        #if DEBUG
        DebugAITraceStore.shared.transition(trace, to: .parsing)
        #endif
        let bill = Self.extractBill(from: lines, context: context, captureSource: .vision)
        diagLog("RuleEngine", "截图提取结果: \(bill.map { "金额=\($0.amount ?? 0) 商户=\($0.merchant ?? "-") 分类=\($0.category ?? "-") 日期=\($0.time ?? "-")" } ?? "无")", category: .ai)
        let bills = bill.map { [$0] } ?? []
        #if DEBUG
        DebugAITraceStore.shared.finish(
            trace,
            status: .succeeded,
            stage: .completed,
            ocrText: ocr,
            parsedCount: bills.count
        )
        #endif
        return bills
        } catch {
            #if DEBUG
            DebugAITraceStore.shared.finish(trace, error: error)
            #endif
            throw error
        }
    }

    // MARK: - 账单/支付截图专用提取（OCR 全屏文字 → 1 笔）
    // 通用规则，不依赖固定布局：优先取「实付/合计/付款」等关键词旁的金额，排除电话/订单号/优惠。

    private static func extractBill(
        from lines: [CaptureLine],
        context: LocalAIContext,
        captureSource: CaptureSource
    ) -> BillInfo? {
        let processableLines = lines.filter { !$0.trimmedText.isEmpty }
        let joined = processableLines.map(\.trimmedText).joined(separator: "\n")
        let confidence = 0.6

        // 1) 找“最终支付/扣费”关键词旁的金额（各 App 通用）
        let payKeywords = ["实付款", "实付", "实际支付", "实际付款", "付款金额", "支付金额", "支付成功",
                           "已支付", "应付", "待付款", "合计", "总计", "订单金额", "支付",
                           "扣费", "扣款", "消费", "交易金额", "订单总价", "实收"]
        var amountMatch: AmountMatch?
        for kw in payKeywords {
            let p1 = "\(kw)[^0-9\\-]{0,8}[-¥￥]?\\s*([0-9]+(?:\\.[0-9]{1,2})?)"
            guard let match = firstRegexMatch(joined, pattern: p1),
                  let v = match.group(1),
                  let d = Double(v),
                  d > 0, d < 100000 else {
                continue
            }
            let rawText = match.fullText.trimmingCharacters(in: .whitespacesAndNewlines)
            let line = locateLine(in: processableLines, containingAll: [kw, v])
                ?? locateLine(in: processableLines, containingAny: [v, kw])
            amountMatch = AmountMatch(
                value: d,
                rawText: rawText,
                locator: line?.locator,
                keyword: kw
            )
            break
        }
        // 1b) 独立的带符号金额行（如公交扣费「-1.60」「- ¥1.60」），单独成行且是唯一金额时采纳
        if amountMatch == nil {
            for line in processableLines {
                if let match = firstRegexMatch(
                    line.trimmedText,
                    pattern: "^[-¥￥\\s]*([0-9]+\\.[0-9]{1,2})$"
                ),
                   let d = match.group(1),
                   let v = Double(d), v > 0, v < 5000 {
                    amountMatch = AmountMatch(
                        value: v,
                        rawText: line.trimmedText,
                        locator: line.locator,
                        keyword: nil
                    )
                    break
                }
            }
        }
        // 2) 退化：全屏所有“¥数字”，取最大的合理值（<5000）
        if amountMatch == nil {
            let pattern = "[-¥￥]\\s*([0-9]+(?:\\.[0-9]{1,2})?)"
            var best: (value: Double, rawText: String, group: String)?
            for match in allRegexMatches(joined, pattern: pattern) {
                guard let rawNumber = match.group(1),
                      let value = Double(rawNumber),
                      value > 0, value < 5000 else {
                    continue
                }
                if best == nil || value > best!.value {
                    best = (
                        value: value,
                        rawText: match.fullText.trimmingCharacters(in: .whitespacesAndNewlines),
                        group: rawNumber
                    )
                }
            }
            if let best {
                let line = locateLine(in: processableLines, containingAll: [best.rawText])
                    ?? locateLine(in: processableLines, containingAny: [best.group, best.rawText])
                amountMatch = AmountMatch(
                    value: best.value,
                    rawText: best.rawText,
                    locator: line?.locator,
                    keyword: nil
                )
            }
        }
        guard let finalAmount = amountMatch else { return nil }

        var bill = BillInfo()
        bill.amount = -abs(finalAmount.value)
        bill.type = .expense
        let merchantMatch = extractMerchantMatch(from: processableLines)
        bill.merchant = merchantMatch?.value
        let categoryMatch = categoryMatch(in: joined)
        bill.category = categoryMatch?.name
        let dateMatch = extractDateFromScreenshotDetail(joined, now: context.now)
        bill.time = dateMatch.value
        bill.confidence = confidence

        var evidence: [CaptureEvidence] = [
            CaptureEvidence(
                source: .extraction,
                field: .amount,
                captureSource: captureSource,
                rawText: finalAmount.rawText,
                locator: finalAmount.locator,
                confidence: confidence
            ),
        ]
        let typeKeyword = finalAmount.keyword
        let typeLine = typeKeyword.flatMap {
            locateLine(in: processableLines, containingAll: [$0])
        } ?? locateLine(in: processableLines, containingAny: [finalAmount.rawText])
        evidence.append(CaptureEvidence(
            source: .extraction,
            field: .type,
            captureSource: captureSource,
            rawText: typeKeyword ?? finalAmount.rawText,
            locator: typeLine?.locator ?? finalAmount.locator,
            confidence: confidence
        ))
        if let merchantMatch {
            evidence.append(CaptureEvidence(
                source: .extraction,
                field: .merchant,
                captureSource: captureSource,
                rawText: merchantMatch.value,
                locator: merchantMatch.line.locator,
                confidence: confidence
            ))
        }
        if let categoryMatch {
            let line = locateLine(
                in: processableLines,
                containingAny: [categoryMatch.keyword]
            )
            evidence.append(CaptureEvidence(
                source: .extraction,
                field: .category,
                captureSource: captureSource,
                rawText: categoryMatch.keyword,
                locator: line?.locator,
                confidence: confidence
            ))
        }
        if let rawDate = dateMatch.rawText, !dateMatch.isDefault {
            let line = locateLine(in: processableLines, containingAny: [rawDate])
            evidence.append(CaptureEvidence(
                source: .extraction,
                field: .date,
                captureSource: captureSource,
                rawText: rawDate,
                locator: line?.locator,
                confidence: confidence
            ))
        } else {
            evidence.append(CaptureEvidence(
                source: .systemDefault,
                field: .date,
                captureSource: captureSource,
                rawText: nil,
                locator: nil,
                confidence: nil
            ))
        }
        bill.evidence = CaptureEvidence.deduplicated(evidence)
        return bill
    }

    // 商户：优先顶部含“店/商家/餐厅”等或第一行有意义的中文短行；排除金额/电话/地址关键词

    private static func extractMerchantMatch(
        from lines: [CaptureLine]
    ) -> (value: String, line: CaptureLine)? {
        let skipWords = ["订单", "支付", "金额", "合计", "实付", "电话", "地址", "收货", "备注",
                         "发票", "时间", "配送", "打包", "优惠", "红包", "退款", "客服", "号码"]
        for line in lines.filter({ !$0.trimmedText.isEmpty }).prefix(12) {
            let s = line.trimmedText
            if s.isEmpty { continue }
            if s.rangeOfCharacter(from: .decimalDigits) != nil { continue }    // 含数字跳过
            if s.contains("¥") || s.contains("￥") { continue }
            if skipWords.contains(where: { s.contains($0) }) { continue }
            let chinese = s.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
            if chinese >= 2 && s.count <= 20 { return (s, line) }
        }
        return nil
    }

    private static func categoryMatch(in text: String) -> (name: String, keyword: String)? {
        for rule in CategoryGuesser.rules {
            if let keyword = rule.keys.first(where: { text.contains($0) }) {
                return (rule.name, keyword)
            }
        }
        return nil
    }

    private static func extractDateFromScreenshotDetail(
        _ text: String,
        now: Date
    ) -> DateDetail {
        let patterns = ["(\\d{4})[-/年.](\\d{1,2})[-/月.](\\d{1,2})"]
        for p in patterns {
            if let match = firstRegexMatch(text, pattern: p),
               let y = match.group(1).flatMap(Int.init),
               let m = match.group(2).flatMap(Int.init),
               let d = match.group(3).flatMap(Int.init) {
                var comps = DateComponents()
                comps.year = y; comps.month = m; comps.day = d
                if let date = Calendar.current.date(from: comps) {
                    return DateDetail(
                        value: ISO8601DateFormatter().string(from: date),
                        rawText: match.fullText.trimmingCharacters(in: .whitespacesAndNewlines),
                        isDefault: false
                    )
                }
            }
        }
        return DateDetail(
            value: ISO8601DateFormatter().string(from: now),
            rawText: nil,
            isDefault: true
        )
    }

    private static func recognizeLines(image: UIImage) async throws -> [CaptureLine] {
        guard let cg = image.cgImage else { throw AIError.invalidImage }
        let cancellation = VisionOCRCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[CaptureLine], Error>) in
                // 只允许 resume 一次，避免 double-resume 崩溃
                let resumed = OSAllocatedUnfairLock(initialState: false)
                @Sendable func finish(_ result: Result<[CaptureLine], Error>) {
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
                    var lines: [CaptureLine] = []
                    for observation in obs {
                        guard let candidate = observation.topCandidates(1).first else { continue }
                        lines.append(CaptureLine(
                            rawText: candidate.string,
                            lineNumber: lines.count + 1,
                            region: observation.boundingBox
                        ))
                    }
                    finish(.success(lines))
                }
                req.recognitionLanguages = ["zh-Hans", "en-US"]
                req.recognitionLevel = .accurate
                if cancellation.attach(req) {
                    finish(.failure(CancellationError()))
                    return
                }
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                Task.detached(priority: .userInitiated) {
                    do { try handler.perform([req]) }
                    catch { finish(.failure(error)) }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func locateLine(
        in lines: [CaptureLine],
        containingAll needles: [String]
    ) -> CaptureLine? {
        let nonEmptyNeedles = needles.filter { !$0.isEmpty }
        guard !nonEmptyNeedles.isEmpty else { return nil }
        return lines.first { line in
            nonEmptyNeedles.allSatisfy { line.trimmedText.contains($0) }
        }
    }

    private static func locateLine(
        in lines: [CaptureLine],
        containingAny needles: [String]
    ) -> CaptureLine? {
        let nonEmptyNeedles = needles.filter { !$0.isEmpty }
        for needle in nonEmptyNeedles {
            if let match = lines.first(where: { $0.trimmedText.contains(needle) }) {
                return match
            }
        }
        return nil
    }

    // MARK: - 正则辅助

    private static func firstRegexMatch(_ text: String, pattern: String) -> RegexMatch? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = re.firstMatch(
            in: text,
            range: NSRange(location: 0, length: ns.length)
        ) else {
            return nil
        }
        return regexMatch(match, in: ns)
    }

    private static func allRegexMatches(_ text: String, pattern: String) -> [RegexMatch] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { regexMatch($0, in: ns) }
    }

    private static func regexMatch(_ match: NSTextCheckingResult, in text: NSString) -> RegexMatch? {
        guard match.numberOfRanges > 0 else { return nil }
        let fullRange = match.range(at: 0)
        guard fullRange.location != NSNotFound,
              NSMaxRange(fullRange) <= text.length else {
            return nil
        }
        var groups: [String] = []
        if match.numberOfRanges > 1 {
            for index in 1..<match.numberOfRanges {
                let range = match.range(at: index)
                if range.location != NSNotFound,
                   NSMaxRange(range) <= text.length {
                    groups.append(text.substring(with: range))
                } else {
                    groups.append("")
                }
            }
        }
        return RegexMatch(
            fullText: text.substring(with: fullRange),
            groupTexts: groups
        )
    }
}

private final class VisionOCRCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var request: VNRecognizeTextRequest?
    private var cancelled = false

    func attach(_ request: VNRecognizeTextRequest) -> Bool {
        lock.lock()
        if cancelled {
            lock.unlock()
            request.cancel()
            return true
        }
        self.request = request
        lock.unlock()
        return false
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let request = self.request
        lock.unlock()
        request?.cancel()
    }
}
