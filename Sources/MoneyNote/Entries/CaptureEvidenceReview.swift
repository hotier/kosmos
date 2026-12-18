import Foundation

struct CaptureEvidenceReview: Equatable, Sendable {
    struct Field: Identifiable, Equatable, Sendable {
        let field: EntryField
        let source: FieldSource
        let status: FieldStatus
        let evidence: [CaptureEvidence]
        let candidates: [LedgerCandidate]
        let failureCode: EntryValidationErrorCode?

        var id: EntryField { field }

        var confidence: Double? {
            evidence.compactMap(\.confidence).filter(\.isFinite).max()
        }

        var hasContent: Bool {
            !evidence.isEmpty
                || !candidates.isEmpty
                || failureCode != nil
                || status == .ambiguous
                || status == .invalid
        }

        var accessibilityDescription: String {
            var parts = [
                "\(field.evidenceDisplayName)，来源：\(source.evidenceDisplayName)，状态：\(status.evidenceDisplayName)",
            ]
            for item in evidence {
                parts.append(item.accessibilityDescription)
            }
            if !candidates.isEmpty {
                let names = candidates.map(\.name).joined(separator: "、")
                parts.append("候选：\(names)")
            }
            if let failureCode {
                parts.append("错误：\(failureCode.evidenceDescription)")
            }
            return parts.joined(separator: "；")
        }
    }

    let fields: [Field]
    let generalEvidence: [CaptureEvidence]

    var isEmpty: Bool {
        fields.isEmpty && generalEvidence.isEmpty
    }

    static func make(from draft: TransactionDraft) -> CaptureEvidenceReview {
        let allEvidence = CaptureEvidence.deduplicated(draft.evidence)
        var fields: [Field] = []
        for field in EntryField.allCases {
            let provenance = draft.fieldProvenance[field]
                ?? FieldProvenance(source: .missing, status: .missing)
            let provenanceEvidence = provenance.evidence.filter {
                $0.field == field || $0.field == nil
            }
            let draftEvidence = allEvidence.filter { $0.field == field }
            let evidence = CaptureEvidence.deduplicated(provenanceEvidence + draftEvidence)
            let review = Field(
                field: field,
                source: provenance.source,
                status: provenance.status,
                evidence: evidence,
                candidates: deduplicatedCandidates(provenance.candidates),
                failureCode: provenance.failureCode
            )
            if review.hasContent {
                fields.append(review)
            }
        }
        let usedEvidence = Set(fields.flatMap(\.evidence))
        let general = CaptureEvidence.deduplicated(
            allEvidence.filter { $0.field == nil && !usedEvidence.contains($0) }
        )
        return CaptureEvidenceReview(fields: fields, generalEvidence: general)
    }

    private static func deduplicatedCandidates(
        _ candidates: [LedgerCandidate]
    ) -> [LedgerCandidate] {
        var seen = Set<LedgerCandidate>()
        return candidates.filter { seen.insert($0).inserted }
    }
}

extension EntryField {
    var evidenceDisplayName: String {
        switch self {
        case .amount: return "金额"
        case .type: return "交易类型"
        case .date: return "时间"
        case .book: return "账本"
        case .category: return "分类"
        case .account: return "账户"
        case .toAccount: return "转入账户"
        case .transfer: return "转账"
        case .merchant: return "交易方"
        case .productName: return "商品名"
        case .note: return "备注"
        case .tags: return "标签"
        case .currency: return "币种"
        }
    }
}

extension FieldSource {
    var evidenceDisplayName: String {
        switch self {
        case .userInput: return "用户输入"
        case .extraction: return "识别提取"
        case .uniqueMatch: return "唯一匹配"
        case .defaultConfiguration: return "默认配置"
        case .history: return "历史记录"
        case .systemDefault: return "系统默认"
        case .derived: return "推断"
        case .missing: return "未填写"
        }
    }
}

extension FieldStatus {
    var evidenceDisplayName: String {
        switch self {
        case .resolved: return "已确定"
        case .missing: return "缺失"
        case .ambiguous: return "待选择"
        case .invalid: return "无效"
        }
    }
}

extension CaptureSource {
    var evidenceDisplayName: String {
        switch self {
        case .text: return "文字"
        case .vision: return "图片"
        }
    }
}

extension CaptureLocator {
    var evidenceDescription: String {
        switch self {
        case .textLine(let line):
            return "文本第 \(line) 行"
        case .normalizedRegion(let x, let y, let width, let height):
            return "图片区域（x \(percent(x))，y \(percent(y))，宽 \(percent(width))，高 \(percent(height))）"
        }
    }

    private func percent(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return "\(Int((value * 100).rounded()))%"
    }
}

extension CaptureEvidence {
    var confidenceText: String? {
        guard let confidence, confidence.isFinite else { return nil }
        let clamped = min(max(confidence, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }

    var accessibilityDescription: String {
        var parts: [String] = []
        if let captureSource {
            parts.append("\(captureSource.evidenceDisplayName)捕获")
        }
        if let rawText {
            parts.append("原文：\(rawText)")
        }
        if let confidenceText {
            parts.append("置信度：\(confidenceText)")
        }
        if let locator {
            parts.append(locator.evidenceDescription)
        }
        if parts.isEmpty {
            return "\(source.evidenceDisplayName)，无原文"
        }
        return "\(source.evidenceDisplayName)，\(parts.joined(separator: "，"))"
    }
}

extension EntryValidationErrorCode {
    var evidenceDescription: String {
        switch self {
        case .amountMissing: return "请填写金额。"
        case .amountInvalid: return "金额格式无效，请填写最多两位小数的数字。"
        case .amountMustBePositive: return "金额必须大于 0。"
        case .amountOutOfRange: return "金额超出允许范围。"
        case .amountSignConflictsWithType: return "金额方向与交易类型冲突。"
        case .dateMissing: return "请填写交易时间。"
        case .dateInvalid: return "交易时间格式无效。"
        case .dateOutOfRange: return "交易时间超出支持范围。"
        case .dateInFuture: return "交易时间不能晚于今天。"
        case .typeMissing: return "请明确交易类型。"
        case .typeAmbiguous, .typeConflict: return "交易类型存在歧义。"
        case .bookMissing, .bookNotFound, .bookAmbiguous: return "当前账本无效或存在歧义。"
        case .categoryMissing, .categoryNotFound: return "请选择有效分类。"
        case .categoryAmbiguous: return "分类存在多个候选，请明确选择。"
        case .categoryTypeMismatch: return "分类与交易类型不匹配。"
        case .accountMissing, .accountNotFound: return "请选择有效账户。"
        case .accountAmbiguous: return "账户存在多个候选，请明确选择。"
        case .toAccountMissing, .toAccountNotFound: return "转账需要选择有效的转入账户。"
        case .toAccountAmbiguous: return "转入账户存在多个候选，请明确选择。"
        case .sameTransferAccount: return "转出与转入账户不能相同。"
        case .unexpectedDestinationAccount: return "非转账交易不能填写转入账户。"
        case .currencyMismatch, .transferCurrencyMismatch: return "账户或交易币种不一致。"
        }
    }
}
